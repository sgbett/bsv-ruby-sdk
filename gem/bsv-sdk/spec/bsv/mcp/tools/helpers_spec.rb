# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BSV::MCP::Tools::Helpers do
  describe '.resolve_network_sym' do
    let(:config) { BSV::MCP::Config.new(network: 'testnet') }

    it 'takes the call before the server settings' do
      expect(described_class.resolve_network_sym('mainnet', config)).to eq(:mainnet)
    end

    it 'takes the server settings when the call names no network' do
      expect(described_class.resolve_network_sym(nil, config)).to eq(:testnet)
    end

    it 'takes the call alone when there are no server settings' do
      expect(described_class.resolve_network_sym('testnet', nil)).to eq(:testnet)
    end

    ['main', 'Testnet', 'regtest', '', ' testnet', :testnet, 1].each do |value|
      it "raises for #{value.inspect}" do
        expect { described_class.resolve_network_sym(value, config) }
          .to raise_error(ArgumentError, "network must be 'mainnet' or 'testnet'")
      end
    end

    it 'does not repeat the value in the error' do
      expect { described_class.resolve_network_sym('sekrit', config) }.to raise_error(ArgumentError) { |e| expect(e.message).not_to include('sekrit') }
    end
  end

  describe '.success_response' do
    subject(:wire) { described_class.success_response({ a: 1 }).to_h }

    it 'carries the payload as text' do
      expect(JSON.parse(wire[:content].first[:text])).to eq('a' => 1)
    end

    it 'carries the payload as structured content' do
      expect(wire[:structuredContent]).to eq({ a: 1 })
    end

    it 'is not marked as an error' do
      expect(wire[:isError]).to be false
    end
  end

  describe '.error_response' do
    subject(:wire) { described_class.error_response('it broke').to_h }

    it 'carries the message as text' do
      expect(JSON.parse(wire[:content].first[:text])).to eq('error' => 'it broke')
    end

    it 'carries the message as structured content' do
      expect(wire[:structuredContent]).to eq({ error: 'it broke' })
    end

    it 'is marked as an error' do
      expect(wire[:isError]).to be true
    end

    it 'carries further fields beside the message, in the text and as structured content' do
      detailed = described_class.error_response('it broke', txid: 'ab' * 32, outcome: 'not_known').to_h

      expect(detailed[:structuredContent]).to eq({ error: 'it broke', txid: 'ab' * 32, outcome: 'not_known' })
      expect(JSON.parse(detailed[:content].first[:text])).to eq(detailed[:structuredContent].transform_keys(&:to_s))
    end
  end
end
