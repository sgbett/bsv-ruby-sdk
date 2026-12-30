# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # Builds, signs, and broadcasts a simple P2PKH payment transaction.
      #
      # Checks its input, fetches the sender's coins, builds a transaction
      # with a payment output and, when it is not dust, a change output,
      # signs every input and broadcasts it in Extended Format (EF/BRC-30).
      #
      # This is the most complex MCP tool: it orchestrates WIF → PrivateKey
      # → PublicKey → address → UTXO fetch → tx build → sign → broadcast.
      # See docs/reference/mcp.md for what it returns and how it fails.
      class BroadcastP2pkh < ::MCP::Tool
        tool_name 'broadcast_p2pkh'

        description <<~DESC.strip
          Build, sign, and broadcast a P2PKH payment transaction.

          WARNING: This tool broadcasts a REAL transaction to the BSV network
          and SPENDS REAL SATOSHIS. Use testnet for testing.

          The tool:
          1. Checks the WIF and the recipient address are for the call's network
          2. Fetches UTXOs for the sender address via WhatsOnChain, skipping
             any already spent in a pending transaction
          3. Selects UTXOs, largest first, until they cover the amount and the fee
          4. Builds a transaction with a payment output and, if it is at least
             546 satoshis, a change output; smaller change goes to the fee
          5. Signs all inputs with the WIF key (P2PKH, SIGHASH_ALL|FORKID)
          6. Broadcasts it in Extended Format (EF/BRC-30)

          Parameters:
          - wif: sender's private key in WIF format. The key is used only
            for this call and is never stored by the server.
          - to_address: recipient P2PKH address (P2SH is refused)
          - satoshis: amount to send in satoshis (must be > 0)
          - network: 'mainnet' or 'testnet' — overrides the server default

          Returns:
          - txid: the transaction ID
          - tx_status: the broadcaster's status (e.g. 'SEEN_ON_NETWORK')
          - hex: the raw transaction hex (plain format, not EF)

          Errors are returned as error responses, not raised, and never repeat
          the input. Once the transaction has been sent, an error carries txid
          and outcome in its structured content:
          - outcome 'rejected': the broadcaster refused it
          - outcome 'not_known': it may have been broadcast. Look the
            transaction up by its txid before retrying: a retry can pay twice.

          Fee model: SatoshisPerKilobyte at 100 sat/kB (SDK default).
          Change returns to the sender address.
        DESC

        # 21 million coins, the most that can exist, and so the most one payment
        # can carry. It also keeps an absurd number out of the arithmetic.
        MAX_SATOSHIS = 2_100_000_000_000_000

        input_schema(
          type: 'object',
          properties: {
            wif: {
              type: 'string',
              description: 'Sender private key in WIF format.',
              maxLength: InputChecks::MAX_LENGTH
            },
            to_address: {
              type: 'string',
              description: 'Recipient P2PKH address.',
              maxLength: InputChecks::MAX_LENGTH
            },
            satoshis: {
              type: 'integer',
              description: 'Amount to send in satoshis.',
              minimum: 1,
              maximum: MAX_SATOSHIS
            },
            network: {
              type: 'string',
              enum: %w[mainnet testnet],
              description: 'Network to broadcast on. Overrides the server default.'
            }
          },
          required: %w[wif to_address satoshis],
          additionalProperties: false
        )

        # Minimum output value to avoid dust rejection.
        DUST_THRESHOLD = 546

        # The SDK's default fee model, the one +Tx#fee+ uses.
        FEE_MODEL = BSV::Transaction::FeeModels::SatoshisPerKilobyte.new

        def self.call(wif:, to_address:, satoshis:, network: nil, server_context: nil)
          net_sym = Helpers.resolve_network_sym(network, server_context)

          private_key = InputChecks.private_key(wif, net_sym, field: 'wif')
          recipient_hash = InputChecks.address_hash(to_address, net_sym, field: 'to_address')
          sender_address = private_key.public_key.address(network: net_sym)

          woc = BSV::Network::Providers::WhatsOnChain.default(network: net_sym)
          utxo_result = woc.call(:get_utxos_all, sender_address)
          return Helpers.error_response("UTXO fetch failed: #{Helpers.clean_service_text(utxo_result.message)}") unless utxo_result.http_success?

          return Helpers.error_response('No UTXOs found for sender address — the address may have no funds') if utxo_result.data.empty?

          # A coin WhatsOnChain already shows as spent in a pending transaction
          # would make this one a double spend.
          spendable = utxo_result.data.reject { |entry| entry['isSpentInMempoolTx'] }.map do |entry|
            BSV::Network::UTXO.new(
              tx_hash: entry['tx_hash'], tx_pos: entry['tx_pos'],
              value: entry['value'], height: entry['height']
            )
          end
          if spendable.empty?
            return Helpers.error_response('No spendable coins — every coin of the sender address is already spent in a pending transaction')
          end

          tx = plan_payment(spendable, satoshis, recipient_hash, private_key)
          return Helpers.error_response(insufficient_funds(spendable, satoshis)) if tx.nil?

          tx.sign_all

          broadcast(tx, build_arc(net_sym, server_context), server_context&.arc_api_key)
        rescue InputChecks::InvalidInput => e
          Helpers.error_response(e.message)
        end

        # Sends +tx+ and reports what became of it. From here on the payment
        # may have gone out, so every answer carries the txid, and the one
        # rescue covers the broadcast call alone: a dropped connection or a
        # timeout is *not known*, not a failure.
        # @api private
        def self.broadcast(tx, arc, arc_api_key)
          txid = tx.txid_hex # MCP tool boundary: display-order hex
          reply = begin
            arc.call(:broadcast, tx)
          rescue StandardError
            nil
          end

          outcome = BroadcastOutcome.classify(reply, txid)
          return Helpers.success_response(txid: txid, tx_status: outcome.tx_status, hex: tx.to_hex) if outcome.kind == :accepted

          Helpers.error_response(failure_message(outcome, txid, arc_api_key), txid: txid, outcome: outcome.kind.to_s)
        end
        private_class_method :broadcast

        # @api private
        def self.failure_message(outcome, txid, arc_api_key)
          detail = [outcome.reason, Helpers.clean_service_text(outcome.service_text, arc_api_key)].compact.reject(&:empty?).join(': ')
          if outcome.kind == :rejected
            "Transaction #{txid} was rejected by the broadcaster (#{detail})."
          else
            "It is not known whether transaction #{txid} was accepted (#{detail}). " \
              'Look it up by its txid before retrying: a retry can pay twice.'
          end
        end
        private_class_method :failure_message

        # @api private
        def self.insufficient_funds(spendable, satoshis)
          available = "Insufficient funds — available: #{spendable.sum(&:satoshis)} satoshis"
          # An amount out of range is not repeated: it may be millions of digits.
          return "#{available}, and the amount is more than can exist" if satoshis > MAX_SATOSHIS

          "#{available}, which cannot cover #{satoshis} satoshis and the fee"
        end
        private_class_method :insufficient_funds

        # Builds the unsigned payment from the largest coins first, adding one
        # until the coins cover the amount and the fee of the transaction as it
        # will be built. Returns nil when they never do.
        #
        # The fee comes from the SDK's fee model on that transaction, rather
        # than +Tx#fee+, which does nothing when there is no change output and
        # so never checks that the fee is covered. A change output below the
        # dust threshold is dropped and its satoshis go to the fee, which
        # shrinks the transaction, so the fee is checked again against the
        # shape that is sent.
        # @api private
        def self.plan_payment(coins, satoshis, recipient_hash, private_key)
          return if satoshis > MAX_SATOSHIS

          selected = []
          coins.sort_by { |coin| [-coin.satoshis, coin.tx_hash, coin.tx_pos] }.each do |coin|
            selected << coin
            surplus = selected.sum(&:satoshis) - satoshis
            next if surplus.negative?

            with_change = assemble(selected, satoshis, recipient_hash, private_key, change: true)
            change = surplus - FEE_MODEL.compute_fee(with_change)
            if change >= DUST_THRESHOLD
              with_change.outputs.last.satoshis = change
              return with_change
            end

            without_change = assemble(selected, satoshis, recipient_hash, private_key, change: false)
            return without_change if surplus >= FEE_MODEL.compute_fee(without_change)
          end
          nil
        end
        private_class_method :plan_payment

        # An unsigned transaction spending +coins+ to the recipient, with a
        # change output of 0 satoshis last when +change+ is true.
        # @api private
        def self.assemble(coins, satoshis, recipient_hash, private_key, change:)
          tx = BSV::Transaction::Tx.new
          sender_hash = private_key.public_key.hash160

          # Wire inputs with EF metadata (source_satoshis + source_locking_script)
          coins.each do |coin|
            input = BSV::Transaction::TransactionInput.new(
              prev_wtxid: BSV::Transaction::TransactionInput.wtxid_from_hex(coin.tx_hash),
              prev_tx_out_index: coin.tx_pos
            )
            input.source_satoshis = coin.satoshis
            input.source_locking_script = BSV::Script::Script.p2pkh_lock(sender_hash)
            input.unlocking_script_template = BSV::Transaction::P2PKH.new(private_key)
            tx.add_input(input)
          end

          tx.add_output(BSV::Transaction::TransactionOutput.new(
                          satoshis: satoshis, locking_script: BSV::Script::Script.p2pkh_lock(recipient_hash)
                        ))
          if change
            tx.add_output(BSV::Transaction::TransactionOutput.new(
                            satoshis: 0, locking_script: BSV::Script::Script.p2pkh_lock(sender_hash), change: true
                          ))
          end
          tx
        end
        private_class_method :assemble

        # Chooses the broadcaster, and is the only place that hands out the
        # API key: the +BSV_ARC_URL+ endpoint, for a call on +BSV_NETWORK+,
        # gets it. Any other call goes to the GorillaPool default for its
        # network, which takes no key and must never see one.
        # @api private
        def self.build_arc(net_sym, server_context)
          if server_context&.arc_url && net_sym.to_s == server_context.network
            return BSV::Network::Protocols::ARC.new(base_url: server_context.arc_url, api_key: server_context.arc_api_key)
          end

          BSV::Network::Providers::GorillaPool.default(testnet: net_sym == :testnet).protocol_for(:broadcast)
        end
        private_class_method :build_arc
      end
    end
  end
end
