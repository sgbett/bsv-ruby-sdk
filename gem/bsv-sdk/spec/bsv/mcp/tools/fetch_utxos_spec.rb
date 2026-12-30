# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'BSV::MCP::Tools::FetchUtxos' do
  subject(:tool) { BSV::MCP::Tools::FetchUtxos }

  let(:config) { BSV::MCP::Config.new }

  let(:mock_http_class) do
    Class.new do
      include FakeHttpResponse

      def initialize(code, body)
        @code = code
        @body = body
      end

      def request(_uri, _req)
        fake_http_response(@code, @body)
      end
    end
  end

  let(:utxo_response_body) do
    {
      'address' => '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa',
      'script' => 'deadbeef',
      'result' => [
        { 'tx_hash' => 'aabb1122', 'tx_pos' => 0, 'value' => 100_000, 'height' => 800_000 },
        { 'tx_hash' => 'ccdd3344', 'tx_pos' => 2, 'value' => 50_000, 'height' => 0 }
      ],
      'error' => ''
    }.to_json
  end

  let(:address) { '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa' }
  let(:key) { BSV::Primitives::PrivateKey.from_hex('01' * 32) }
  let(:testnet_address) { key.public_key.address(network: :testnet) }

  def stub_woc(code, body, network: :mainnet)
    http = mock_http_class.new(code, body)
    provider = BSV::Network::Providers::WhatsOnChain.default(network: network, http_client: http)
    allow(BSV::Network::Providers::WhatsOnChain).to receive(:default).and_return(provider)
  end

  describe '.call' do
    context 'with a successful response' do
      before { stub_woc(200, utxo_response_body) }

      it 'returns an MCP::Tool::Response' do
        response = tool.call(address: address, server_context: config)
        expect(response).to be_a(MCP::Tool::Response)
      end

      it 'is not an error response' do
        response = tool.call(address: address, server_context: config)
        expect(response.error?).to be false
      end

      it 'returns an array of UTXOs' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:utxos]).to be_an(Array)
        expect(result[:utxos].length).to eq(2)
      end

      it 'maps UTXO fields correctly' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        first = result[:utxos].first
        expect(first[:tx_hash]).to eq('aabb1122')
        expect(first[:tx_pos]).to eq(0)
        expect(first[:satoshis]).to eq(100_000)
        expect(first[:height]).to eq(800_000)
      end

      it 'includes the address in the result' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:address]).to eq(address)
      end

      it 'includes the network in the result' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:network]).to eq('mainnet')
      end

      it 'includes structured_content' do
        response = tool.call(address: address, server_context: config)
        expect(response.structured_content[:utxos]).to be_an(Array)
      end
    end

    context 'when querying testnet' do
      it 'passes testnet to the provider' do
        stub_woc(200, '[]', network: :testnet)

        result = JSON.parse(tool.call(address: testnet_address, network: 'testnet', server_context: config).content.first.text, symbolize_names: true)
        expect(result[:network]).to eq('testnet')
      end
    end

    context 'when the API returns an error' do
      before { stub_woc(404, 'Address not found') }

      it 'returns an error response' do
        response = tool.call(address: address, server_context: config)
        expect(response.error?).to be true
      end

      it 'includes the error message' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:error]).to be_a(String)
        expect(result[:error]).not_to be_empty
      end

      it 'includes the HTTP status code in the error message' do
        result = JSON.parse(tool.call(address: address, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:error]).to include('404')
      end
    end
  end

  describe '.call with an address that is refused' do
    let!(:recorder) { record_requests([{ host: 'api.whatsonchain.com', body: '[]' }]) }
    let(:hash) { BSV::Primitives::Digest.hash160('recipient') }

    def encoded(prefix)
      BSV::Primitives::Base58.check_encode(hash, prefix: prefix.b)
    end

    {
      'a WIF' => lambda(&:to_wif),
      'a testnet address on a mainnet call' => ->(key) { key.public_key.address(network: :testnet) },
      'a P2SH address' => ->(_key) { BSV::Primitives::Base58.check_encode('r' * 20, prefix: "\x05".b) },
      'an address with a path in it' => ->(_key) { '1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa/../../x' },
      'an address with a non-ASCII character' => ->(key) { "#{key.public_key.address[0..-2]}\u00e9" },
      'a string that is far too long' => ->(_key) { '1' * 5_000 }
    }.each do |label, build|
      it "refuses #{label} without a request" do
        input = build.call(key)

        expect_refused(tool.call(address: input, server_context: config), input, recorder)
      end
    end

    it 'refuses an address with a wrong checksum' do
      broken = address.dup
      broken[-1] = broken[-1] == '2' ? '3' : '2'

      expect_refused(tool.call(address: broken, server_context: config), broken, recorder)
    end

    it 'refuses a mainnet address on a testnet call' do
      expect_refused(tool.call(address: address, network: 'testnet', server_context: config), address, recorder)
    end

    it 'looks up an address for the call\'s network' do
      tool.call(address: testnet_address, network: 'testnet', server_context: config)

      expect(recorder.requests.map(&:path)).to eq(["/v1/bsv/test/address/#{testnet_address}/unspent/all"])
    end
  end

  describe '.call when the service answers with text that is not clean' do
    it 'shows it as valid UTF-8 without control characters' do
      record_requests([{ host: 'api.whatsonchain.com', code: 502, body: "bad gateway caf\xE9\e[0m\u0000 done".b }])
      response = tool.call(address: address, server_context: config)

      expect(response.error?).to be(true)
      expect(response.structured_content[:error]).to be_valid_encoding
      expect(response.structured_content[:error]).not_to match(/[[:cntrl:]]/)
      expect(response.structured_content[:error]).to include('bad gateway', '502')
      expect { JSON.parse(response.content.first.text) }.not_to raise_error
    end
  end

  describe '.call with coins marked as spent in a pending transaction' do
    let(:marked) { { 'tx_hash' => 'a' * 64, 'tx_pos' => 0, 'value' => 50_000, 'height' => 800_000, 'isSpentInMempoolTx' => true } }
    let(:unmarked) { { 'tx_hash' => 'b' * 64, 'tx_pos' => 1, 'value' => 7_000, 'height' => 800_000, 'isSpentInMempoolTx' => false } }
    let(:markerless) { { 'tx_hash' => 'c' * 64, 'tx_pos' => 2, 'value' => 300, 'height' => 0 } }

    def utxos_of(body)
      record_requests([{ host: 'api.whatsonchain.com', body: JSON.generate(body) }])
      response = tool.call(address: address, server_context: config)
      [response, response.structured_content]
    end

    it 'leaves a marked coin out of the list' do
      _response, result = utxos_of([marked, unmarked, markerless])

      expect(result[:utxos].map { |utxo| utxo[:tx_hash] }).to eq(['b' * 64, 'c' * 64])
    end

    it 'keeps a coin that is marked false, and one with no marker at all' do
      _response, result = utxos_of([unmarked, markerless])

      expect(result[:utxos].map { |utxo| utxo[:satoshis] }).to eq([7_000, 300])
    end

    it 'answers with an empty list, not an error, when every coin is marked' do
      response, result = utxos_of([marked, marked.merge('tx_pos' => 1)])

      expect(response.error?).to be(false)
      expect(result[:utxos]).to eq([])
    end
  end
end
