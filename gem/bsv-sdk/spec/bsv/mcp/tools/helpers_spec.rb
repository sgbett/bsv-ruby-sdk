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

    ['main', 'Testnet', 'regtest', '', ' testnet', :testnet, 1, false].each do |value|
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

  describe '.clean_service_text' do
    it 'returns nil when there was no text' do
      expect(described_class.clean_service_text(nil)).to be_nil
    end

    it 'makes invalid UTF-8 valid and replaces control characters' do
      cleaned = described_class.clean_service_text("caf\xE9\e[0m\u0000 ok".b)

      expect(cleaned).to be_valid_encoding
      expect(cleaned).not_to match(/[[:cntrl:]]/)
    end

    it 'cannot raise, whatever the encodings of the text and the secret' do
      texts = ["caf\xE9".b, "caf\u00e9", "caf\xFF".dup.force_encoding(Encoding::UTF_8), 'abc'.encode('UTF-16LE'), 42]
      secrets = ["s\xE9".b, "s\u00e9", "s\xFF".dup.force_encoding(Encoding::UTF_8), 'abc'.encode('UTF-16LE'), '']

      texts.product(secrets).each do |text, secret|
        expect { described_class.clean_service_text(text, secret) }.not_to raise_error
      end
    end

    it 'replaces invisible and direction-changing characters' do
      text = "pay \u202Eevil\u202C \u200Bnow\uFEFF line\u2028break\u2029end"

      expect(described_class.clean_service_text(text)).to eq('pay  evil   now  line break end')
    end

    it 'shortens long text' do
      expect(described_class.clean_service_text('x' * 1_000).length).to be <= described_class::MAX_SERVICE_TEXT + 3
    end

    it 'removes the secret before the cut' do
      text = "#{'x' * (described_class::MAX_SERVICE_TEXT - 3)}s3cret-value"

      expect(described_class.clean_service_text(text, 's3cret-value')).not_to include('s3c')
    end

    it 'removes the secret in any letter case, and takes it literally' do
      expect(described_class.clean_service_text('for K3Y.S3CRET and k3y-s3cret', 'k3y.s3cret')).to eq('for [redacted] and k3y-s3cret')
    end
  end
end
