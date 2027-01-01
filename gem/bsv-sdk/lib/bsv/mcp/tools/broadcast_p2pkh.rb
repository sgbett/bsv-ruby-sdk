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

          An error never repeats the input. Once the transaction has been
          sent, an error carries txid and outcome in its structured content:
          - outcome 'rejected': the broadcaster refused it
          - outcome 'not_known': it may have been broadcast. Look the
            transaction up by its txid before retrying: a retry can pay twice.
            Not finding it does not prove that it was not sent. The error also
            carries hex, and broadcasting that again is safe: it is the same
            payment.

          An error returned by this tool without a txid, an internal error
          included, means that nothing was sent. No answer at all, such as a
          client timeout or a lost connection, is not known: check the
          sender's address before paying again.

          The same txid twice is one payment, not two: a second call for the
          same amount and address can build the same transaction. A 'rejected'
          does not settle an earlier 'not_known' with the same txid.

          Fee model: SatoshisPerKilobyte at 100 sat/kB (SDK default).
          Change returns to the sender address.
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
              minimum: 1,
              maximum: InputChecks::MAX_SATOSHIS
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

        # A P2PKH payment known only by its counts, which is all its size
        # depends on. The fee model can price it without the transaction being
        # built, so choosing among thousands of coins stays cheap.
        PaymentShape = Data.define(:input_count, :output_count) do
          # @return [Integer] the same as +Tx#estimated_size+ for that payment
          def estimated_size
            version_and_lock_time = 8
            input = 32 + 4 + 1 + BSV::Transaction::P2PKH::ESTIMATED_SCRIPT_LENGTH + 4
            output = 8 + 1 + 25
            counts = [input_count, output_count].sum { |count| BSV::Transaction::VarInt.encode(count).bytesize }
            version_and_lock_time + counts + (input * input_count) + (output * output_count)
          end
        end

        def self.call(wif:, to_address:, satoshis:, network: nil, server_context: nil)
          net_sym = Helpers.resolve_network_sym(network, server_context)

          private_key = InputChecks.private_key(wif, net_sym, field: 'wif')
          recipient_hash = InputChecks.address_hash(to_address, net_sym, field: 'to_address')
          satoshis = InputChecks.satoshis(satoshis, field: 'satoshis')
          sender_address = private_key.public_key.address(network: net_sym)

          woc = BSV::Network::Providers::WhatsOnChain.default(network: net_sym)
          utxo_result = woc.call(:get_utxos_all, sender_address)
          return Helpers.error_response(fetch_failure(utxo_result)) unless utxo_result.http_success?

          return Helpers.error_response('No UTXOs found for sender address — the address may have no funds') if utxo_result.data.empty?

          spendable = Helpers.spendable_utxos(utxo_result.data)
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
        # timeout is *not known*, not a failure. Only the exception's class is
        # kept, since its message could hold anything.
        # @api private
        def self.broadcast(tx, arc, arc_api_key)
          dtxid_hex = tx.dtxid_hex
          sent = { txid: dtxid_hex, hex: tx.to_hex } # MCP tool boundary: the client knows it as txid
          reply = begin
            arc.call(:broadcast, tx)
          rescue StandardError, ScriptError, SystemStackError => e
            BSV::Network::ProtocolResponse.new(nil, http_success: false, error_message: e.class.name)
          end

          outcome = BroadcastOutcome.classify(reply, dtxid_hex)
          return Helpers.success_response(**sent, tx_status: outcome.tx_status) if outcome.kind == :accepted

          message = failure_message(outcome, dtxid_hex, arc_api_key)
          return Helpers.error_response(message, outcome: 'rejected', **sent.slice(:txid)) if outcome.kind == :rejected

          Helpers.error_response(message, outcome: 'not_known', **sent)
        end
        private_class_method :broadcast

        # @api private
        def self.failure_message(outcome, dtxid_hex, arc_api_key)
          detail = [outcome.reason, Helpers.clean_service_text(outcome.service_text, arc_api_key)].compact.reject(&:empty?).join(': ')
          if outcome.kind == :rejected
            return "Transaction #{dtxid_hex} was rejected by the broadcaster (#{detail}). " \
                   'If an earlier answer for the same txid was not known, this does not settle it: look it up before paying again. ' \
                   'Not finding it does not prove that it was not sent.'
          end

          "It is not known whether transaction #{dtxid_hex} was accepted (#{detail}). " \
            'Look it up by its txid before retrying: a retry can pay twice. ' \
            'Not finding it does not prove that it was not sent. ' \
            'Broadcasting the returned hex again is safe: it is the same payment.'
        end
        private_class_method :failure_message

        # @api private
        def self.fetch_failure(result)
          code = " (HTTP #{result.code})" if result.code
          "UTXO fetch failed#{code}: #{Helpers.clean_service_text(result.message)}"
        end
        private_class_method :fetch_failure

        # @api private
        def self.insufficient_funds(spendable, satoshis)
          "Insufficient funds — available: #{spendable.sum(&:satoshis)} satoshis, " \
            "which cannot cover #{satoshis} satoshis and the fee"
        end
        private_class_method :insufficient_funds

        # Builds the unsigned payment from the largest coins first, adding one
        # until the coins cover the amount and the fee. Returns nil when they
        # never do.
        #
        # The fee comes from the SDK's fee model, rather than +Tx#fee+, which
        # does nothing when there is no change output and so never checks that
        # the fee is covered. A change output below the dust threshold is
        # dropped and its satoshis go to the fee, which shrinks the
        # transaction, so the fee is checked again against the shape that is
        # sent.
        # @api private
        def self.plan_payment(coins, satoshis, recipient_hash, private_key)
          largest_first = coins.sort_by { |coin| [-coin.satoshis, coin.tx_hash, coin.tx_pos] }
          surplus = -satoshis

          largest_first.each.with_index(1) do |coin, count|
            surplus += coin.satoshis
            change = surplus - fee(count, outputs: 2)
            if change >= DUST_THRESHOLD
              return assemble(largest_first.first(count), satoshis, recipient_hash, private_key, change: change)
            elsif surplus >= fee(count, outputs: 1)
              return assemble(largest_first.first(count), satoshis, recipient_hash, private_key)
            end
          end
          nil
        end
        private_class_method :plan_payment

        # @api private
        def self.fee(input_count, outputs:)
          FEE_MODEL.compute_fee(PaymentShape.new(input_count: input_count, output_count: outputs))
        end
        private_class_method :fee

        # An unsigned transaction spending +coins+ to the recipient, with
        # +change+ satoshis, if any, going back to the sender last.
        # @api private
        def self.assemble(coins, satoshis, recipient_hash, private_key, change: nil)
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
                            satoshis: change, locking_script: BSV::Script::Script.p2pkh_lock(sender_hash), change: true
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
