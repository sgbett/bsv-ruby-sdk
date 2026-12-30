# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BSV::MCP::Tools::Helpers do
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
  end
end
