# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # Builds, signs, and broadcasts a simple P2PKH payment transaction.
      #
      # Fetches UTXOs for the sender's address, constructs a transaction
      # with one payment output and one change output, signs all inputs
      # with the provided private key, and submits to ARC in Extended
      # Format (EF/BRC-30).
      #
      # This is the most complex MCP tool: it orchestrates WIF → PrivateKey
      # → PublicKey → address → UTXO fetch → tx build → sign → broadcast.
      class BroadcastP2pkh < ::MCP::Tool
        tool_name 'broadcast_p2pkh'

        description <<~DESC.strip
          Build, sign, and broadcast a P2PKH payment transaction.

          WARNING: This tool broadcasts a REAL transaction to the BSV network
          and SPENDS REAL SATOSHIS. Use testnet for testing.

          The tool:
          1. Derives the sender address from the WIF private key
          2. Fetches UTXOs for the sender address via WhatsOnChain
          3. Selects sufficient UTXOs (greedy: largest first)
          4. Builds a transaction with a payment output and a change output
          5. Signs all inputs with the WIF key (P2PKH, SIGHASH_ALL|FORKID)
          6. Submits to ARC in Extended Format (EF/BRC-30)
          7. Returns txid, status, and the raw hex

          Parameters:
          - wif: sender's private key in WIF format. The key is used only
            for this call and is never stored by the server.
          - to_address: recipient P2PKH address
          - satoshis: amount to send in satoshis (must be > 0)
          - network: 'mainnet' or 'testnet' — overrides the server default

          Returns:
          - txid: the broadcast transaction ID
          - tx_status: ARC status string (e.g. 'SEEN_ON_NETWORK')
          - hex: the raw transaction hex (plain format, not EF)

          Error conditions (returned as error responses, not raised):
          - Invalid WIF key
          - No UTXOs found for sender
          - Insufficient funds (balance < satoshis + estimated fee)
          - Change below dust (546 sat): change is absorbed into the fee
          - ARC broadcast rejection

          Technical notes:
          - All inputs have source_satoshis and source_locking_script set,
            enabling Extended Format (EF/BRC-30) submission to ARC.
          - Fee model: SatoshisPerKilobyte at 100 sat/kB (SDK default).
          - Change returns to the sender address.
          - UTXO selection: greedy descending by value.
        DESC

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
              minimum: 1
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

        # The widest value an output's 8-byte amount field can hold.
        MAX_OUTPUT_SATOSHIS = (2**64) - 1

        # The SDK's default fee model, the one +Tx#fee+ uses.
        FEE_MODEL = BSV::Transaction::FeeModels::SatoshisPerKilobyte.new

        MAX_SERVICE_TEXT = 200

        def self.call(wif:, to_address:, satoshis:, network: nil, server_context: nil)
          net_sym = Helpers.resolve_network_sym(network, server_context)

          private_key = InputChecks.private_key(wif, net_sym, field: 'wif')
          recipient_hash = InputChecks.address_hash(to_address, net_sym, field: 'to_address')
          sender_address = private_key.public_key.address(network: net_sym)

          woc = BSV::Network::Providers::WhatsOnChain.default(network: net_sym)
          utxo_result = woc.call(:get_utxos_all, sender_address)
          return Helpers.error_response("UTXO fetch failed: #{clean_service_text(utxo_result.message)}") unless utxo_result.http_success?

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
          detail = [outcome.reason, clean_service_text(outcome.service_text, arc_api_key)].compact.reject(&:empty?).join(': ')
          if outcome.kind == :rejected
            "Transaction #{txid} was rejected by the broadcaster (#{detail})."
          else
            "It is not known whether transaction #{txid} was accepted (#{detail}). " \
              'Look it up by its txid before retrying: a retry can pay twice.'
          end
        end
        private_class_method :failure_message

        # Text from a service is shown only valid, free of control characters
        # and of the API key, and short. The key goes before the cut, so a
        # key that straddles it is not left half showing.
        # @api private
        def self.clean_service_text(text, secret = nil)
          return if text.nil?

          cleaned = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?').gsub(/[[:cntrl:]]/, ' ')
          cleaned = cleaned.gsub(secret, '[redacted]') if secret
          cleaned.length > MAX_SERVICE_TEXT ? "#{cleaned[0, MAX_SERVICE_TEXT]}..." : cleaned
        end
        private_class_method :clean_service_text

        # @api private
        def self.insufficient_funds(spendable, satoshis)
          "Insufficient funds — available: #{spendable.sum(&:satoshis)} satoshis, which cannot cover #{satoshis} satoshis and the fee"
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
          return if satoshis > MAX_OUTPUT_SATOSHIS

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
