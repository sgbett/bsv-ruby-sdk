# frozen_string_literal: true

require 'spec_helper'
require 'pp'

RSpec.describe BSV::MCP::Server do
  let(:config) { BSV::MCP::Config.new }

  describe '.build' do
    subject(:server) { described_class.build(config) }

    it 'returns an MCP::Server instance' do
      expect(server).to be_a(MCP::Server)
    end

    it 'returns the server that refuses requests which could run on the wrong network' do
      expect(server).to be_a(BSV::MCP::StrictServer)
    end

    it 'sets the server name to bsv-sdk' do
      expect(server.name).to eq('bsv-sdk')
    end

    it 'sets the version from BSV::VERSION' do
      expect(server.version).to eq(BSV::VERSION)
    end

    it 'includes the network in the instructions' do
      expect(server.instructions).to include(config.network)
    end

    it 'registers all six tools' do
      tool_names = server.tools.keys
      expect(tool_names).to include('generate_key', 'decode_tx', 'fetch_utxos', 'fetch_tx',
                                    'check_balance', 'broadcast_p2pkh')
    end

    it 'lists and runs a tool added after the server was built' do
      server.define_tool(name: 'added_later') { MCP::Tool::Response.new([{ type: 'text', text: 'it ran' }]) }
      listed = server.handle({ jsonrpc: '2.0', id: 1, method: 'tools/list' })
      called = server.handle({ jsonrpc: '2.0', id: 2, method: 'tools/call', params: { name: 'added_later', arguments: {} } })

      expect(listed[:result][:tools].map { |tool| tool[:name] }).to include('added_later', 'broadcast_p2pkh')
      expect(called[:result][:content].first[:text]).to eq('it ran')
    end

    it 'hands the config to the tools as their context' do
      expect(server.server_context).to be(config)
    end

    context 'with an ARC key' do
      let(:config) { BSV::MCP::Config.new(arc_url: 'https://arc.example.com', arc_api_key: 'k3y-s3cret') }

      it 'does not show the key in inspect' do
        expect(server.inspect).not_to include('k3y-s3cret')
      end

      it 'does not show the key in pp' do
        expect(server.pretty_inspect).not_to include('k3y-s3cret')
      end

      it 'does not put the key in the instructions' do
        expect(server.instructions).not_to include('k3y-s3cret')
      end
    end

    it 'uses Config.new when no config is given' do
      built = described_class.build
      expect(built).to be_a(MCP::Server)
    end
  end

  describe '.start' do
    let(:transport) { instance_double(BSV::MCP::StrictStdioTransport, open: nil) }

    before { allow(BSV::MCP::StrictStdioTransport).to receive(:new).and_return(transport) }

    it 'serves over the stdio transport that checks each frame' do
      described_class.start(config)

      expect(transport).to have_received(:open)
    end

    it 'warns that a key with no URL is not used' do
      config = BSV::MCP::Config.new(arc_api_key: 'k3y-s3cret')

      expect { described_class.start(config) }.to output(/BSV_ARC_API_KEY is set but BSV_ARC_URL is not/).to_stderr
    end

    it 'does not repeat the key in the warning' do
      config = BSV::MCP::Config.new(arc_api_key: 'k3y-s3cret')

      expect { described_class.start(config) }.not_to output(/k3y-s3cret/).to_stderr
    end

    it 'says nothing of the key when a URL is set' do
      config = BSV::MCP::Config.new(arc_url: 'https://arc.example.com', arc_api_key: 'k3y-s3cret')

      expect { described_class.start(config) }.not_to output(/BSV_ARC_API_KEY/).to_stderr
    end
  end
end
