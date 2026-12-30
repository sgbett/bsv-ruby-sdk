# frozen_string_literal: true

require 'spec_helper'

# A request that could run on a network the caller did not mean is refused
# before any tool runs, on both routes a request takes into the server:
# Server#handle_json, and the stdio transport, which parses a frame itself.
#
# rubocop:disable-next RSpec/DescribeClass
RSpec.describe 'BSV MCP request refusal' do
  let(:server) { BSV::MCP::Server.build(BSV::MCP::Config.new(network: 'testnet')) }
  let(:key) { BSV::Primitives::PrivateKey.from_hex('01' * 32) }
  let(:wif) { key.to_wif(network: :testnet) }
  let(:address) { key.public_key.address(network: :testnet) }
  let(:payment) { %("wif":"#{wif}","to_address":"#{address}","satoshis":1000) }
  let!(:recorder) { record_requests([]) }

  before { allow(BSV::MCP::Tools::BroadcastP2pkh).to receive(:call).and_call_original }

  def frame(arguments, beside: '', request_id: 1, name: 'broadcast_p2pkh')
    %({"jsonrpc":"2.0","id":#{request_id},"method":"tools/call","params":{"name":"#{name}","arguments":{#{arguments}}#{beside}}})
  end

  def batch(*frames)
    "[#{frames.join(',')}]"
  end

  def over_handle_json(raw)
    JSON.parse(server.handle_json(raw))
  end

  # Real IO objects, as the program has: the transport reads $stdin and writes $stdout.
  def over_stdio(raw)
    input_reader, input_writer = IO.pipe
    output_reader, output_writer = IO.pipe
    input_writer.write("#{raw}\n")
    input_writer.close
    saved = [$stdin, $stdout]
    begin
      $stdin = input_reader
      $stdout = output_writer
      BSV::MCP::StrictStdioTransport.new(server).open
    ensure
      $stdin, $stdout = saved
      output_writer.close
    end
    lines = output_reader.read.lines
    expect(lines.size).to eq(1)
    JSON.parse(lines.first)
  ensure
    [input_reader, output_reader].each(&:close)
  end

  def as_list(response)
    response.is_a?(Array) ? response : [response]
  end

  def by_id(response)
    as_list(response).to_h { |r| [r['id'], r] }
  end

  def expect_refusal(response, code)
    expect(refused = as_list(response).filter_map { |r| r.dig('error', 'code') }).to include(code)
    expect(refused).not_to be_empty
    expect(BSV::MCP::Tools::BroadcastP2pkh).not_to have_received(:call)
    expect(recorder.requests).to be_empty
    expect(response.to_json).not_to include(wif)
  end

  shared_examples 'a strict server' do
    describe 'a network beside the arguments' do
      let(:stray) { frame(payment, beside: ',"network":"mainnet"') }

      it 'is refused, with no tool run' do
        expect_refusal(send_request.call(stray), -32_602)
      end

      it 'is refused in a batch, while the rest of the batch is answered' do
        answers = by_id(send_request.call(batch(frame('', request_id: 1, name: 'generate_key'), frame(payment, beside: ',"network":"mainnet"', request_id: 2))))

        expect(answers[1].dig('result', 'structuredContent', 'network')).to eq('testnet')
        expect_refusal(answers[2], -32_602)
      end

      it 'is refused on tools/list' do
        raw = '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"network":"mainnet"}}'

        expect(send_request.call(raw).dig('error', 'code')).to eq(-32_602)
      end

      it 'does not stop a network inside the arguments' do
        response = send_request.call(frame('"network":"mainnet"', name: 'generate_key'))

        expect(response.dig('result', 'structuredContent', 'network')).to eq('mainnet')
      end
    end

    describe 'a repeated key' do
      let(:repeated) { frame(%(#{payment},"network":"testnet","network":"mainnet")) }

      it 'is refused, with no tool run' do
        expect_refusal(send_request.call(repeated), -32_700)
      end

      it 'is refused when it is at the top of the request' do
        raw = repeated.sub('"id":1,', '"id":1,"method":"tools/call",')

        expect_refusal(send_request.call(raw), -32_700)
      end

      it 'is refused in a batch, which then answers nothing' do
        response = send_request.call(batch(frame('', request_id: 1, name: 'generate_key'), frame(%(#{payment},"network":"testnet","network":"mainnet"), request_id: 2)))

        expect_refusal(response, -32_700)
        expect(as_list(response).select { |r| r.key?('result') }).to be_empty
      end

      it 'is refused when the same value is repeated' do
        expect_refusal(send_request.call(frame(%(#{payment},"satoshis":1000))), -32_700)
      end

      it 'does not catch the same key in different objects' do
        raw = frame('', name: 'generate_key', beside: ',"_meta":{"a":{"n":1},"b":{"n":2},"c":[{"n":1},{"n":2}]}')

        expect(send_request.call(raw).dig('result', 'isError')).to be false
      end
    end
  end

  # json before 3 lets the last copy of a repeated key win when not asked otherwise.
  [false, true].each do |as_json_two|
    context "with a parser that #{as_json_two ? 'accepts' : 'refuses'} a repeated key by default" do
      before do
        next unless as_json_two

        allow(JSON).to receive(:parse).and_wrap_original do |original, source, **options|
          original.call(source, allow_duplicate_key: true, **options)
        end
      end

      { 'Server#handle_json' => :over_handle_json, 'the stdio transport' => :over_stdio }.each do |route, router|
        context "when sent over #{route}" do
          let(:send_request) { method(router) }

          it_behaves_like 'a strict server'
        end
      end
    end
  end
end
