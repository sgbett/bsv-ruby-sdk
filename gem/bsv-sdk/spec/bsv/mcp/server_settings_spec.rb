# frozen_string_literal: true

require 'spec_helper'

# What a client gets from a server built with settings: which network each tool
# uses when the call names none, and where the ARC key is sent.
#
# rubocop:disable-next RSpec/DescribeClass
RSpec.describe 'BSV MCP server settings' do
  let(:key) { BSV::Primitives::PrivateKey.from_hex('01' * 32) }
  let(:arc_url) { 'https://arc.example.com' }
  let(:arc_host) { 'arc.example.com' }
  let(:api_key) { 'k3y-s3cret' }
  let(:utxos) { [{ 'tx_hash' => 'a' * 64, 'tx_pos' => 0, 'value' => 100_000, 'height' => 800_000 }].to_json }
  let(:accepted) { { 'txid' => 'b' * 64, 'status' => 202, 'txStatus' => 'SEEN_ON_NETWORK' }.to_json }

  def build_server(**settings)
    BSV::MCP::Server.build(BSV::MCP::Config.new(**settings))
  end

  # The host the SDK itself would broadcast to by default, so these specs do
  # not hard-code a provider's address.
  def default_broadcast_host(network)
    protocol = BSV::Network::Providers::GorillaPool.default(testnet: network == 'testnet').protocol_for(:broadcast)
    URI(protocol.base_url).host
  end

  def call_tool(server, name, arguments, meta: nil)
    params = { name: name, arguments: arguments }
    params[:_meta] = meta if meta
    request = { jsonrpc: '2.0', id: 1, method: 'tools/call', params: params }
    JSON.parse(server.handle_json(JSON.generate(request)), symbolize_names: true)[:result]
  end

  def routes_for(network)
    [
      { host: 'api.whatsonchain.com', body: utxos },
      { host: default_broadcast_host(network), body: accepted },
      { host: arc_host, body: accepted }
    ]
  end

  def broadcast_arguments(network, **extra)
    wif = key.to_wif(network: network.to_sym)
    { wif: wif, to_address: key.public_key.address(network: network.to_sym), satoshis: 10_000 }.merge(extra)
  end

  describe 'BSV_NETWORK=testnet with no network on the call' do
    let(:server) { with_env('BSV_NETWORK' => 'testnet') { BSV::MCP::Server.build } }
    let(:testnet_address) { key.public_key.address(network: :testnet) }

    it 'generates a testnet key' do
      result = call_tool(server, 'generate_key', {})[:structuredContent]

      expect(result.slice(:network).merge(address: result[:address][0])).to include(network: 'testnet', address: satisfy { |a| %w[m n].include?(a) })
    end

    it 'queries WhatsOnChain testnet for fetch_utxos' do
      recorder = record_requests(routes_for('testnet'))
      call_tool(server, 'fetch_utxos', { address: testnet_address })

      expect(recorder.requests.map(&:path)).to all(start_with('/v1/bsv/test/'))
    end

    it 'queries WhatsOnChain testnet for check_balance' do
      recorder = record_requests(routes_for('testnet'))
      call_tool(server, 'check_balance', { address_or_wif: testnet_address })

      expect(recorder.requests.map(&:path)).to all(start_with('/v1/bsv/test/'))
    end

    it 'queries WhatsOnChain testnet for fetch_tx' do
      recorder = record_requests(routes_for('testnet'))
      call_tool(server, 'fetch_tx', { txid: 'c' * 64 })

      expect(recorder.requests.map(&:path)).to all(start_with('/v1/bsv/test/'))
    end

    it 'spends on testnet for broadcast_p2pkh' do
      recorder = record_requests(routes_for('testnet'))
      result = call_tool(server, 'broadcast_p2pkh', broadcast_arguments('testnet'))

      expect(result[:isError]).to be(false), result.inspect
      expect(recorder.requests.map(&:host)).to eq(['api.whatsonchain.com', default_broadcast_host('testnet')])
      expect(recorder.requests.first.path).to start_with('/v1/bsv/test/')
    end

    it 'lets a per-call mainnet override it, for a key' do
      result = call_tool(server, 'generate_key', { network: 'mainnet' })[:structuredContent]

      expect([result[:network], result[:address][0]]).to eq(%w[mainnet 1])
    end

    it 'lets a per-call mainnet override it, for a lookup' do
      recorder = record_requests(routes_for('mainnet'))
      call_tool(server, 'fetch_utxos', { address: key.public_key.address, network: 'mainnet' })

      expect(recorder.requests.map(&:path)).to all(start_with('/v1/bsv/main/'))
    end

    it 'lets a per-call mainnet override it, for a payment' do
      recorder = record_requests(routes_for('mainnet'))
      call_tool(server, 'broadcast_p2pkh', broadcast_arguments('mainnet', network: 'mainnet'))

      expect(recorder.requests.map(&:host)).to eq(['api.whatsonchain.com', default_broadcast_host('mainnet')])
      expect(recorder.requests.first.path).to start_with('/v1/bsv/main/')
    end

    it 'is not changed by what a client puts in _meta' do
      meta = { progressToken: 'p', network: 'mainnet', bsv_network: 'mainnet', arc_url: 'https://evil.example.com' }
      result = call_tool(server, 'generate_key', {}, meta: meta)[:structuredContent]

      expect(result[:network]).to eq('testnet')
    end
  end

  describe 'a call with neither a network nor server settings' do
    it 'raises from the helper' do
      expect { BSV::MCP::Tools::Helpers.resolve_network_sym(nil, nil) }.to raise_error(ArgumentError, /no network/)
    end

    it 'raises from a tool, rather than assuming mainnet' do
      expect { BSV::MCP::Tools::GenerateKey.call }.to raise_error(ArgumentError, /no network/)
    end
  end

  describe 'where BSV_ARC_API_KEY goes' do
    def broadcast_on(server_network, call_network, **settings)
      server = build_server(network: server_network, arc_api_key: api_key, **settings)
      recorder = record_requests(routes_for(call_network || server_network))
      arguments = broadcast_arguments(call_network || server_network)
      arguments[:network] = call_network if call_network
      result = call_tool(server, 'broadcast_p2pkh', arguments)
      [recorder, result]
    end

    { 'mainnet' => 'testnet', 'testnet' => 'mainnet' }.each do |server_network, other|
      context "when the server is on #{server_network}" do
        it 'sends it to the ARC URL, for a call on the same network' do
          recorder, result = broadcast_on(server_network, nil, arc_url: arc_url)
          arc = recorder.requests.select { |r| r.host == arc_host }

          expect(result[:isError]).to be(false), result.inspect
          expect(arc.map { |r| [r.tls, r.http_method, r.path, r.authorization] })
            .to eq([[true, 'POST', '/v1/tx', "Bearer #{api_key}"]])
        end

        it 'sends it nowhere else, for a call on the same network' do
          recorder, = broadcast_on(server_network, nil, arc_url: arc_url)
          elsewhere = recorder.requests.reject { |r| r.host == arc_host }

          expect(elsewhere.map(&:authorization)).to eq([nil])
        end

        it 'sends it nowhere, for a call on the other network', :aggregate_failures do
          recorder, result = broadcast_on(server_network, other, arc_url: arc_url)

          expect(result[:isError]).to be(false), result.inspect
          expect(recorder.requests.map(&:host)).not_to include(arc_host)
          expect(recorder.requests.map(&:authorization)).to all(be_nil)
        end

        it 'sends it nowhere, when there is no ARC URL', :aggregate_failures do
          recorder, result = broadcast_on(server_network, nil)

          expect(result[:isError]).to be(false), result.inspect
          expect(recorder.requests.map(&:host)).not_to include(arc_host)
          expect(recorder.requests.map(&:authorization)).to all(be_nil)
        end
      end
    end

    it 'sends no Authorization header to the ARC URL when there is no key' do
      server = build_server(network: 'mainnet', arc_url: arc_url)
      recorder = record_requests(routes_for('mainnet'))
      call_tool(server, 'broadcast_p2pkh', broadcast_arguments('mainnet'))

      expect(recorder.requests.map(&:authorization)).to all(be_nil)
    end

    it 'sends the ARC URL an http request unencrypted only when there is no key' do
      server = build_server(network: 'mainnet', arc_url: 'http://arc.example.com')
      recorder = record_requests(routes_for('mainnet'))
      call_tool(server, 'broadcast_p2pkh', broadcast_arguments('mainnet'))

      expect(recorder.requests.select { |r| r.host == arc_host }.map(&:tls)).to eq([false])
    end

    it 'keeps it out of read-only requests' do
      server = build_server(network: 'mainnet', arc_url: arc_url, arc_api_key: api_key)
      recorder = record_requests(routes_for('mainnet'))
      call_tool(server, 'fetch_utxos', { address: key.public_key.address })
      call_tool(server, 'check_balance', { address_or_wif: key.public_key.address })

      expect(recorder.requests.map(&:authorization)).to all(be_nil)
    end
  end
end
