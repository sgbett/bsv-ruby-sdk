# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'BSV::MCP::Tools::CheckBalance' do
  subject(:tool) { BSV::MCP::Tools::CheckBalance }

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
        { 'tx_hash' => 'ccdd3344', 'tx_pos' => 1, 'value' => 50_000,  'height' => 0 }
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

  describe '.call with an address' do
    before { stub_woc(200, utxo_response_body) }

    it 'returns an MCP::Tool::Response' do
      expect(tool.call(address_or_wif: address, server_context: config)).to be_a(MCP::Tool::Response)
    end

    it 'is not an error response' do
      expect(tool.call(address_or_wif: address, server_context: config).error?).to be false
    end

    it 'returns the correct balance' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:balance_satoshis]).to eq(150_000)
    end

    it 'returns the correct utxo_count' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:utxo_count]).to eq(2)
    end

    it 'returns the address' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:address]).to eq(address)
    end

    it 'returns the network' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:network]).to eq('mainnet')
    end

    it 'returns utxo details' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      first = result[:utxos].first
      expect(first[:tx_hash]).to eq('aabb1122')
      expect(first[:satoshis]).to eq(100_000)
    end

    it 'includes structured_content' do
      response = tool.call(address_or_wif: address, server_context: config)
      expect(response.structured_content[:balance_satoshis]).to eq(150_000)
    end
  end

  describe '.call with a WIF key' do
    let(:private_key) { BSV::Primitives::PrivateKey.generate }
    let(:derived_address) { private_key.public_key.address(network: :mainnet) }

    before { stub_woc(200, utxo_response_body) }

    it 'derives the address from the WIF and returns it' do
      result = JSON.parse(tool.call(address_or_wif: private_key.to_wif, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:address]).to eq(derived_address)
    end

    it 'returns the correct balance' do
      result = JSON.parse(tool.call(address_or_wif: private_key.to_wif, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:balance_satoshis]).to eq(150_000)
    end
  end

  describe '.call with empty UTXOs' do
    before { stub_woc(200, '[]') }

    it 'returns zero balance' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:balance_satoshis]).to eq(0)
      expect(result[:utxo_count]).to eq(0)
    end
  end

  describe '.call with testnet' do
    before { stub_woc(200, utxo_response_body, network: :testnet) }

    it 'reports testnet in the result' do
      result = JSON.parse(tool.call(address_or_wif: testnet_address, network: 'testnet', server_context: config).content.first.text, symbolize_names: true)
      expect(result[:network]).to eq('testnet')
    end
  end

  describe '.call when the API returns an error' do
    before { stub_woc(404, 'Not found') }

    it 'returns an error response' do
      expect(tool.call(address_or_wif: address, server_context: config).error?).to be true
    end

    it 'includes the error message' do
      result = JSON.parse(tool.call(address_or_wif: address, server_context: config).content.first.text, symbolize_names: true)
      expect(result[:error]).not_to be_nil
    end
  end

  describe '.call with input that is refused' do
    let!(:recorder) { record_requests([{ host: 'api.whatsonchain.com', body: '[]' }]) }
    let(:wif) { key.to_wif }
    let(:testnet_wif) { key.to_wif(network: :testnet) }

    def broken(text)
      mistyped = text.dup
      mistyped[-1] = mistyped[-1] == '2' ? '3' : '2'
      mistyped
    end

    it 'refuses a WIF with one mistyped character, rather than treating it as an address' do
      input = "#{wif[0..-2]}0"

      expect_refused(tool.call(address_or_wif: input, server_context: config), input, recorder)
    end

    it 'refuses a WIF with a wrong checksum' do
      input = broken(wif)

      expect_refused(tool.call(address_or_wif: input, server_context: config), input, recorder)
    end

    it 'refuses a testnet WIF on a mainnet call' do
      expect_refused(tool.call(address_or_wif: testnet_wif, server_context: config), testnet_wif, recorder)
    end

    it 'refuses a mainnet WIF on a testnet call' do
      expect_refused(tool.call(address_or_wif: wif, network: 'testnet', server_context: config), wif, recorder)
    end

    it 'refuses a testnet address on a mainnet call' do
      expect_refused(tool.call(address_or_wif: testnet_address, server_context: config), testnet_address, recorder)
    end

    it 'refuses a P2SH address' do
      p2sh = BSV::Primitives::Base58.check_encode('r' * 20, prefix: "\x05".b)

      expect_refused(tool.call(address_or_wif: p2sh, server_context: config), p2sh, recorder)
    end

    it 'refuses an address with a path in it' do
      input = "#{address}/../../x"

      expect_refused(tool.call(address_or_wif: input, server_context: config), input, recorder)
    end

    it 'refuses input that is far too long, or not a string' do
      long = '1' * 5_000

      expect_refused(tool.call(address_or_wif: long, server_context: config), long, recorder)
      expect_refused(tool.call(address_or_wif: nil, server_context: config), 'nil', recorder)
    end

    it 'looks up the address of a WIF for the call\'s network' do
      tool.call(address_or_wif: testnet_wif, network: 'testnet', server_context: config)

      expect(recorder.requests.map(&:path)).to eq(["/v1/bsv/test/address/#{testnet_address}/unspent/all"])
    end
  end

  describe '.call when the service answers with text that is not clean' do
    it 'shows it as valid UTF-8 without control characters' do
      record_requests([{ host: 'api.whatsonchain.com', code: 502, body: "bad gateway caf\xE9\e[0m\u0000 done".b }])
      response = tool.call(address_or_wif: address, server_context: config)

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
      response = tool.call(address_or_wif: address, server_context: config)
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

    it 'counts only the coins that are not marked, in the count and the balance' do
      _response, result = utxos_of([marked, unmarked, markerless])

      expect(result).to include(balance_satoshis: 7_300, utxo_count: 2)
    end

    it 'reports a balance of 0 and a count of 0 when every coin is marked' do
      _response, result = utxos_of([marked])

      expect(result).to include(balance_satoshis: 0, utxo_count: 0, utxos: [])
    end
  end
end
