# frozen_string_literal: true

# A funded sender and a recorded network for the broadcast_p2pkh specs, so the
# real WhatsOnChain and broadcaster code runs and a spec reads back the
# transaction that was really sent.
RSpec.shared_context 'with a broadcast_p2pkh sender' do
  let(:tool) { BSV::MCP::Tools::BroadcastP2pkh }
  let(:config) { BSV::MCP::Config.new }
  let(:private_key) { BSV::Primitives::PrivateKey.from_hex('01' * 32) }
  let(:wif) { private_key.to_wif }
  let(:recipient_hash) { BSV::Primitives::Digest.hash160('recipient') }
  let(:recipient_address) { BSV::Primitives::Base58.check_encode(recipient_hash, prefix: "\x00".b) }
  let(:accepted) { accepted_reply }
  let(:woc_host) { 'api.whatsonchain.com' }
  let(:broadcast_host) { broadcast_host_for('mainnet') }

  # The host the SDK itself broadcasts to by default, not a hard-coded address.
  def broadcast_host_for(network)
    protocol = BSV::Network::Providers::GorillaPool.default(testnet: network == 'testnet').protocol_for(:broadcast)
    URI(protocol.base_url).host
  end

  # WhatsOnChain's /unspent/all answer for coins worth +values+.
  def coins(*values, spent: [])
    values.each_with_index.map do |value, index|
      { 'tx_hash' => format('%02x', index + 1) * 32, 'tx_pos' => index, 'value' => value, 'height' => 800_000,
        'isSpentInMempoolTx' => spent.include?(index), 'status' => 'confirmed' }
    end
  end

  # +raise_error+ is raised by the broadcaster in place of a reply.
  def record_network(coin_list, reply: accepted, code: 202, host: broadcast_host, raise_error: nil)
    record_requests([
                      { host: woc_host, body: JSON.generate(coin_list) },
                      { host: host, code: code, raise_error: raise_error, body: reply.is_a?(Hash) ? JSON.generate(reply) : reply }
                    ])
  end

  def pay(satoshis, recipient: recipient_address, **options)
    tool.call(wif: wif, to_address: recipient, satoshis: satoshis, server_context: config, **options)
  end

  def broadcasts(recorder)
    recorder.requests.reject { |request| request.host == woc_host }
  end

  # The transactions that reached the broadcaster, decoded from the requests.
  def sent_transactions(recorder)
    broadcasts(recorder).map { |request| BSV::Transaction::Tx.from_ef_hex(JSON.parse(request.body)['rawTx']) }
  end

  def fee_of(tx)
    tx.inputs.sum(&:source_satoshis) - tx.outputs.sum(&:satoshis)
  end

  def error_text(response)
    response.structured_content[:error]
  end
end
