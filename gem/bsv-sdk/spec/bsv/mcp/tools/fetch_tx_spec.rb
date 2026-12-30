# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'BSV::MCP::Tools::FetchTx' do
  subject(:tool) { BSV::MCP::Tools::FetchTx }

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

  # Minimal valid coinbase-style transaction hex
  let(:raw_tx_hex) do
    '0100000001' \
      '0000000000000000000000000000000000000000000000000000000000000000' \
      'ffffffff' \
      '04deadbeef' \
      'ffffffff' \
      '01' \
      '0100000000000000' \
      '00' \
      '00000000'
  end

  let(:txid) { 'abc1234500000000000000000000000000000000000000000000000000000000' }

  def stub_woc(code, body, network: :mainnet)
    http = mock_http_class.new(code, body)
    provider = BSV::Network::Providers::WhatsOnChain.default(network: network, http_client: http)
    allow(BSV::Network::Providers::WhatsOnChain).to receive(:default).and_return(provider)
  end

  describe '.call' do
    context 'with a successful response' do
      before { stub_woc(200, raw_tx_hex) }

      it 'returns an MCP::Tool::Response' do
        response = tool.call(txid: txid, server_context: config)
        expect(response).to be_a(MCP::Tool::Response)
      end

      it 'is not an error response' do
        response = tool.call(txid: txid, server_context: config)
        expect(response.error?).to be false
      end

      it 'returns the raw hex' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:hex]).to be_a(String)
        expect(result[:hex]).not_to be_empty
      end

      it 'returns the txid in display byte order' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:txid]).to match(/\A[0-9a-f]{64}\z/)
      end

      it 'returns version 1' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:version]).to eq(1)
      end

      it 'returns inputs array' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:inputs]).to be_an(Array)
        expect(result[:inputs].length).to eq(1)
      end

      it 'returns outputs array' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:outputs]).to be_an(Array)
        expect(result[:outputs].length).to eq(1)
      end

      it 'includes the network in the result' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:network]).to eq('mainnet')
      end

      it 'includes structured_content' do
        response = tool.call(txid: txid, server_context: config)
        expect(response.structured_content[:txid]).to be_a(String)
        expect(response.structured_content[:hex]).to be_a(String)
      end
    end

    context 'when the API returns an error' do
      before { stub_woc(404, 'Transaction not found') }

      it 'returns an error response' do
        response = tool.call(txid: txid, server_context: config)
        expect(response.error?).to be true
      end

      it 'includes the error message' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:error]).to be_a(String)
        expect(result[:error]).not_to be_empty
      end

      it 'includes the HTTP status code in the error message' do
        result = JSON.parse(tool.call(txid: txid, server_context: config).content.first.text, symbolize_names: true)
        expect(result[:error]).to include('404')
      end
    end

    context 'when querying testnet' do
      it 'passes testnet to the provider' do
        stub_woc(200, raw_tx_hex, network: :testnet)

        result = JSON.parse(tool.call(txid: txid, network: 'testnet', server_context: config).content.first.text, symbolize_names: true)
        expect(result[:network]).to eq('testnet')
      end
    end
  end

  describe '.call with a txid that is refused' do
    let!(:recorder) { record_requests([{ host: 'api.whatsonchain.com', body: raw_tx_hex }]) }

    [
      'unknowntxid',
      "#{'a' * 63}z",
      "#{'a' * 63}/",
      '../../address/1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa/unspent',
      "#{'a' * 63}\u00e9",
      "#{'a' * 64}\n",
      '',
      '1' * 5_000
    ].each do |input|
      it "refuses #{input[0, 20].inspect} without a request" do
        expect_refused(tool.call(txid: input, server_context: config), input, recorder)
      end
    end

    it 'refuses a txid that is not a string' do
      expect_refused(tool.call(txid: nil, server_context: config), 'nil', recorder)
    end

    it 'asks about a txid that is 64 hex characters' do
      tool.call(txid: txid, server_context: config)

      expect(recorder.requests.map(&:path)).to eq(["/v1/bsv/main/tx/#{txid}/hex"])
    end
  end

  describe '.call when the service answers with text that is not clean' do
    it 'shows it as valid UTF-8 without control characters' do
      record_requests([{ host: 'api.whatsonchain.com', code: 502, body: "bad gateway caf\xE9\e[0m\u0000 done".b }])
      response = tool.call(txid: txid, server_context: config)

      expect(response.error?).to be(true)
      expect(response.structured_content[:error]).to be_valid_encoding
      expect(response.structured_content[:error]).not_to match(/[[:cntrl:]]/)
      expect(response.structured_content[:error]).to include('bad gateway', '502')
      expect { JSON.parse(response.content.first.text) }.not_to raise_error
    end
  end
end
