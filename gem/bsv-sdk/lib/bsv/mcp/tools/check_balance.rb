# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # Returns the total confirmed and unconfirmed balance for a BSV address
      # or WIF private key, along with the individual UTXOs.
      #
      # Accepts either a WIF-encoded private key (from which the address is
      # derived) or a plain P2PKH address string, for the call's network.
      # Anything else is refused before WhatsOnChain is contacted.
      class CheckBalance < ::MCP::Tool
        tool_name 'check_balance'

        description <<~DESC.strip
          Check the BSV balance for an address or WIF private key.

          Accepts either a WIF-encoded private key (auto-derives the address)
          or a P2PKH address string directly. The tool detects which was
          supplied automatically.

          Parameters:
          - address_or_wif: a BSV P2PKH address (mainnet starts with '1';
            testnet starts with 'm' or 'n') OR a WIF private key (mainnet
            starts with '5', 'K', or 'L'; testnet starts with '9' or 'c')
          - network: 'mainnet' or 'testnet' — overrides the server default

          Returns:
          - address: the resolved P2PKH address
          - balance_satoshis: total balance across the spendable UTXOs
          - utxo_count: number of spendable outputs
          - utxos: array of { tx_hash, tx_pos, satoshis, height } objects

          Note: a coin that WhatsOnChain shows as already spent in a pending
          transaction is left out of the list, the count and the balance.
          The balance does not distinguish confirmed from unconfirmed. A
          height of 0 indicates an unconfirmed (mempool) UTXO.

          Note: addresses and keys are network-specific. One for the other
          network is refused.
        DESC

        input_schema(
          type: 'object',
          properties: {
            address_or_wif: {
              type: 'string',
              description: 'BSV P2PKH address or WIF private key to check.',
              maxLength: InputChecks::MAX_LENGTH
            },
            network: {
              type: 'string',
              enum: %w[mainnet testnet],
              description: 'Network to query. Overrides the server default.'
            }
          },
          required: ['address_or_wif'],
          additionalProperties: false
        )

        def self.call(address_or_wif:, network: nil, server_context: nil)
          net_sym = Helpers.resolve_network_sym(network, server_context)
          address = InputChecks.address_or_wif(address_or_wif, net_sym, field: 'address_or_wif')

          provider = BSV::Network::Providers::WhatsOnChain.default(network: net_sym)
          utxo_result = provider.call(:get_utxos_all, address)

          unless utxo_result.http_success?
            code = utxo_result.code
            msg = Helpers.clean_service_text(utxo_result.message)
            msg = "#{msg} (HTTP #{code})" if code
            return Helpers.error_response(msg)
          end

          utxos = Helpers.spendable_utxos(utxo_result.data)

          balance = utxos.sum(&:satoshis)
          result = {
            address: address,
            network: net_sym.to_s,
            balance_satoshis: balance,
            utxo_count: utxos.length,
            utxos: utxos.map { |u| Helpers.utxo_to_h(u) }
          }

          Helpers.success_response(result)
        rescue InputChecks::InvalidInput => e
          Helpers.error_response(e.message)
        end
      end
    end
  end
end
