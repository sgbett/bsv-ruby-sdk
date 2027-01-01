# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # Shared helpers used across multiple MCP tools.
      module Helpers
        # Resolve a network string to the SDK symbol (:mainnet or :testnet).
        #
        # Checks the per-call +network_arg+ first, then falls back to the
        # server's {Config}. A call with neither raises: there is no safe
        # network to assume when funds may move.
        #
        # @param network_arg [String, nil] per-call override ('mainnet'/'testnet')
        # @param server_context [Config, MCP::ServerContext, nil] the server's
        #   settings; +mcp+ wraps the {Config} in a ServerContext that forwards to it
        # @return [Symbol] :mainnet or :testnet
        # @raise [ArgumentError] when neither a network nor a context is given,
        #   or the network is anything but 'mainnet' or 'testnet'
        def self.resolve_network_sym(network_arg, server_context)
          net = network_arg.nil? ? server_context&.network : network_arg
          raise ArgumentError, 'no network given and no server settings to take one from' if net.nil?

          case net
          when 'mainnet' then :mainnet
          when 'testnet' then :testnet
          else raise ArgumentError, "network must be 'mainnet' or 'testnet'"
          end
        end

        # Convert a Transaction to a hash suitable for JSON responses.
        #
        # @param tx [Transaction::Tx]
        # @return [Hash]
        def self.transaction_to_h(tx)
          {
            txid: tx.txid_hex, # MCP tool boundary: display-order hex for human consumption
            version: tx.version,
            lock_time: tx.lock_time,
            inputs: tx.inputs.each_with_index.map { |inp, i| input_to_h(inp, i) },
            outputs: tx.outputs.each_with_index.map { |out, i| output_to_h(out, i) }
          }
        end

        # Convert a Transaction::TransactionInput to a hash.
        # @api private
        def self.input_to_h(input, _index)
          unlock_script = input.unlocking_script
          {
            prev_txid: input.dtxid_hex,
            vout: input.prev_tx_out_index,
            script_hex: unlock_script ? unlock_script.to_hex : '',
            script_asm: unlock_script ? unlock_script.to_asm : '',
            sequence: input.sequence
          }
        end

        # Convert a Transaction::TransactionOutput to a hash.
        # @api private
        def self.output_to_h(output, index)
          script = output.locking_script
          {
            index: index,
            satoshis: output.satoshis,
            script_hex: script ? script.to_hex : '',
            script_asm: script ? script.to_asm : '',
            script_type: script ? script.type : 'empty'
          }
        end

        # The coins in a WhatsOnChain +unspent/all+ reply that can be spent,
        # as UTXOs. A coin it marks +isSpentInMempoolTx+ is already spent in a
        # pending transaction, so spending it again would be a double spend and
        # counting it would overstate what there is. A coin with no marker is
        # taken as not spent.
        #
        # @param entries [Array<Hash>] the reply's data
        # @return [Array<BSV::Network::UTXO>]
        def self.spendable_utxos(entries)
          entries.reject { |entry| entry['isSpentInMempoolTx'] }.map do |entry|
            BSV::Network::UTXO.new(
              tx_hash: entry['tx_hash'], tx_pos: entry['tx_pos'],
              value: entry['value'], height: entry['height']
            )
          end
        end

        # Convert a UTXO to a hash.
        # @api private
        def self.utxo_to_h(utxo)
          {
            tx_hash: utxo.tx_hash,
            tx_pos: utxo.tx_pos,
            satoshis: utxo.satoshis,
            height: utxo.height
          }
        end

        # Build a successful MCP response carrying +payload+ as text and as
        # structured content.
        #
        # @param payload [Hash] the tool's result
        # @return [MCP::Tool::Response]
        def self.success_response(payload)
          build_response(payload, error: false)
        end

        # Build an MCP error response. It carries the message as structured
        # content, as {success_response} does for a result, so a client reads
        # it the same way.
        #
        # @param message [String] error description
        # @param details [Hash] further fields for the client to read, such as
        #   the txid of a payment that may have gone out
        # @return [MCP::Tool::Response]
        def self.error_response(message, **details)
          build_response({ error: message }.merge(details), error: true)
        end

        # Control characters, the invisible and direction-changing ones (Unicode
        # category Cf, such as a right-to-left override) and the line and
        # paragraph separators, which would let text read other than as written.
        INVISIBLE = /[[:cntrl:]\p{Cf}\u2028\u2029]/

        # Longest stretch of a service's own text shown in a response.
        MAX_SERVICE_TEXT = 200

        # Text from a service, made safe to show: valid UTF-8, without control,
        # invisible or direction-changing characters or +secret+, and short.
        # The secret goes before the cut, so one that straddles it is not left
        # half showing, and in any letter case, since a service may change it.
        #
        # @param text [#to_s, nil] what the service said
        # @param secret [String, nil] a value that must not appear, such as an API key
        # @return [String, nil] nil when there was no text
        def self.clean_service_text(text, secret = nil)
          return if text.nil?

          cleaned = utf8(text).gsub(INVISIBLE, ' ')
          cleaned = cleaned.gsub(/#{Regexp.escape(utf8(secret))}/i, '[redacted]') if secret && !secret.to_s.empty?
          cleaned.length > MAX_SERVICE_TEXT ? "#{cleaned[0, MAX_SERVICE_TEXT]}..." : cleaned
        end

        # Always valid UTF-8, whatever the encoding it came in, so that the
        # string operations after it cannot raise on a mismatch.
        # @api private
        def self.utf8(value)
          value.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')
        end
        private_class_method :utf8

        # @api private
        def self.build_response(payload, error:)
          ::MCP::Tool::Response.new(
            [::MCP::Content::Text.new(payload.to_json)],
            structured_content: payload,
            error: error
          )
        end
        private_class_method :build_response
      end
    end
  end
end
