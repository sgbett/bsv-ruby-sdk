# frozen_string_literal: true

require 'spec_helper'

# What broadcast_p2pkh tells a client once the transaction has been sent. The
# answers are accepted, rejected and not known (a retry can pay twice), and a
# payment that went out never loses its txid on the way.
RSpec.describe BSV::MCP::Tools::BroadcastP2pkh, '.call outcome' do
  include_context 'with a broadcast_p2pkh sender'

  let(:api_key) { 'k3y-s3cret-0123456789' }
  let(:arc_host) { 'arc.example.com' }

  # The same specs run against the SDK's default broadcaster and an ARC endpoint.
  {
    'the default broadcaster' => :default,
    'an ARC endpoint' => :arc
  }.each do |label, kind|
    context "with #{label}" do
      let(:config) do
        kind == :arc ? BSV::MCP::Config.new(arc_url: "https://#{arc_host}", arc_api_key: api_key) : BSV::MCP::Config.new
      end
      let(:host) { kind == :arc ? arc_host : broadcast_host }

      def network(reply: accepted, code: 202, raise_error: nil)
        record_network(coins(100_000), reply: reply, code: code, host: host, raise_error: raise_error)
      end

      def sent_txid(recorder)
        sent_transactions(recorder).first.txid_hex
      end

      def expect_error(response, outcome, recorder)
        expect(response.error?).to be(true)
        expect(response.structured_content).to include(outcome: outcome, txid: sent_txid(recorder))
        expect(response.structured_content[:error]).to include(sent_txid(recorder))
        expect(response.content.first.text).to include(sent_txid(recorder))
      end

      def expect_not_known(response, recorder)
        expect_error(response, 'not_known', recorder)
        expect(error_text(response)).to include('Look it up by its txid before retrying', 'a retry can pay twice',
                                                'Not finding it does not prove that it was not sent')
        expect(response.structured_content).to include(hex: sent_transactions(recorder).first.to_hex)
      end

      describe 'accepted' do
        BSV::MCP::Tools::BroadcastOutcome::ACCEPTED_STATUSES.each do |status|
          it "reports #{status} as accepted, with the txid it computed" do
            recorder = network(reply: accepted_reply(tx_status: status))
            result = pay(10_000)

            expect(result.error?).to be(false)
            expect(result.structured_content).to eq(txid: sent_txid(recorder), tx_status: status,
                                                    hex: sent_transactions(recorder).first.to_hex)
          end
        end

        it 'reports a status in lower case as the upper-case status' do
          network(reply: accepted_reply(tx_status: 'seen_on_network'))

          expect(pay(10_000).structured_content[:tx_status]).to eq('SEEN_ON_NETWORK')
        end

        if kind == :default
          it 'accepts a reply that does not name a transaction, as a fresh submission does' do
            network(reply: { 'status' => 202, 'txStatus' => 'RECEIVED' })

            expect(pay(10_000).error?).to be(false)
          end
        end

        it 'still reports it accepted when the reply holds control characters and long text' do
          recorder = network(reply: accepted_reply(detail: "\e[31mred\u0000#{'x' * 5_000}"))
          result = pay(10_000)

          expect(result.error?).to be(false)
          expect(result.structured_content[:txid]).to eq(sent_txid(recorder))
        end
      end

      describe 'rejected' do
        [400, 404, 410, 422, 429].each do |code|
          it "reports HTTP #{code} as rejected" do
            recorder = network(code: code, reply: { 'title' => 'transaction rejected', 'detail' => 'bad script', 'reason' => 'bad script' })
            response = pay(10_000)

            expect_error(response, 'rejected', recorder)
            expect(error_text(response)).to include('rejected by the broadcaster', 'bad script')
          end
        end

        it 'reports a 4xx with a refusing txStatus as rejected' do
          recorder = network(code: 422, reply: { 'detail' => 'bad script', 'txStatus' => 'REJECTED' })

          expect_error(pay(10_000), 'rejected', recorder)
        end

        %w[REJECTED INVALID MALFORMED].each do |status|
          it "reports #{status} in a 2xx reply as rejected, whatever the message says" do
            recorder = network(reply: accepted_reply(tx_status: status, detail: 'OK', title: 'OK'))

            expect_error(pay(10_000), 'rejected', recorder)
          end
        end

        it 'says that a rejection does not settle an earlier not known, and gives no hex to send again' do
          network(code: 422, reply: { 'detail' => 'bad script' })
          response = pay(10_000)

          expect(error_text(response)).to include('If an earlier answer for the same txid was not known, this does not settle it',
                                                  'Not finding it does not prove that it was not sent')
          expect(response.structured_content).not_to have_key(:hex)
        end

        it 'does not say a rejection may have gone out' do
          network(code: 422, reply: { 'detail' => 'bad script' })

          expect(error_text(pay(10_000))).not_to include('retry can pay twice')
        end
      end

      describe 'not known' do
        [500, 502, 503, 504].each do |code|
          it "reports HTTP #{code} as not known" do
            recorder = network(code: code, reply: { 'detail' => 'upstream trouble' })

            expect_not_known(pay(10_000), recorder)
          end
        end

        [Net::ReadTimeout, Net::OpenTimeout, Net::WriteTimeout, Errno::ECONNRESET, Errno::EPIPE, EOFError, Timeout::Error,
         RuntimeError, LoadError, SystemStackError].each do |error|
          it "reports #{error} as not known, with the txid" do
            recorder = network(raise_error: error.new('boom'))
            response = pay(10_000)

            expect_not_known(response, recorder)
            expect(error_text(response)).to include("no HTTP reply from the broadcaster: #{error}")
            expect(error_text(response)).not_to include('boom')
          end
        end

        # 408 and 499 are gateway timeouts, and 409 is ARC's catch-all "Generic error".
        [408, 409, 499].each do |code|
          it "reports HTTP #{code} as not known, since it does not show the payment was refused" do
            recorder = network(code: code, reply: { 'title' => 'Generic error', 'detail' => 'something' })
            response = pay(10_000)

            expect_not_known(response, recorder)
            expect(error_text(response)).to include("HTTP #{code}")
          end
        end

        %w[SEEN_ON_NETWORK RECEIVED DOUBLE_SPEND_ATTEMPTED MINED_IN_STALE_BLOCK SEEN_IN_ORPHAN_MEMPOOL].each do |status|
          it "reports a 4xx whose body says #{status} as not known" do
            recorder = network(code: 422, reply: { 'detail' => 'bad script', 'txStatus' => status })

            expect_not_known(pay(10_000), recorder)
          end
        end

        ['SOMETHING_NEW', 'PENDING_RETRY', ' REJECTED ', 'REJECTED ', ' INVALID'].each do |status|
          it "reports a 4xx whose txStatus is #{status.inspect} as not known, since it is not one of the outright refusals" do
            recorder = network(code: 422, reply: { 'detail' => 'bad script', 'txStatus' => status })
            response = pay(10_000)

            expect_not_known(response, recorder)
            expect(error_text(response)).to include('does not clearly refuse')
          end
        end

        it 'reports a 4xx whose extraInfo holds an orphan marker as not known' do
          recorder = network(code: 422, reply: { 'detail' => 'bad script', 'extraInfo' => 'parent is an orphan' })

          expect_not_known(pay(10_000), recorder)
        end

        # ARC lets these change: a double spend can be mined, an orphan can be
        # seen on the network, a stale block's transaction can be mined again.
        %w[DOUBLE_SPEND_ATTEMPTED MINED_IN_STALE_BLOCK ORPHANED SEEN_IN_ORPHAN_MEMPOOL].each do |status|
          it "reports #{status} as not known, saying the status can still change and showing it" do
            recorder = network(reply: accepted_reply(tx_status: status, detail: 'OK', title: 'OK'))
            response = pay(10_000)

            expect_not_known(response, recorder)
            expect(error_text(response)).to include('can still change', status)
          end
        end

        it 'reports an orphan marker in extraInfo as not known, even beside an accepted txStatus' do
          recorder = network(reply: accepted_reply(tx_status: 'SEEN_ON_NETWORK', extraInfo: 'parent is an orphan'))
          response = pay(10_000)

          expect_not_known(response, recorder)
          expect(error_text(response)).to include('can still change', 'SEEN_ON_NETWORK')
        end

        %w[PENDING_RETRY UNKNOWN SOMETHING_NEW].each do |status|
          it "reports #{status} as not known" do
            recorder = network(reply: accepted_reply(tx_status: status))

            expect_not_known(pay(10_000), recorder)
          end
        end

        it 'reports a reply with no txStatus as not known' do
          recorder = network(reply: accepted_reply(tx_status: nil))

          expect_not_known(pay(10_000), recorder)
        end

        it 'reports a reply that is not JSON as not known' do
          recorder = network(reply: 'OK')

          expect_not_known(pay(10_000), recorder)
        end

        it 'reports an empty reply as not known' do
          recorder = network(reply: '')

          expect_not_known(pay(10_000), recorder)
        end

        it 'reports a reply that is not a JSON object as not known' do
          recorder = network(reply: '[1,2]')

          expect_not_known(pay(10_000), recorder)
        end

        BSV::MCP::Tools::BroadcastOutcome::ACCEPTED_STATUSES.first(3).push('REJECTED', 'PENDING_RETRY').each do |status|
          it "reports a reply naming another transaction as not known, whatever its txStatus (#{status})" do
            recorder = network(reply: { 'txid' => 'cd' * 32, 'status' => 202, 'txStatus' => status })

            expect_not_known(pay(10_000), recorder)
          end
        end

        it 'reports a reply whose txid is not a string as not known' do
          recorder = network(reply: { 'txid' => 7, 'status' => 202, 'txStatus' => 'RECEIVED' })

          expect_not_known(pay(10_000), recorder)
        end

        it 'accepts the txid in upper case' do
          network(reply: ->(request) { accepted_reply.call(request).sub(/"txid":"([0-9a-f]+)"/) { "\"txid\":\"#{Regexp.last_match(1).upcase}\"" } })

          expect(pay(10_000).error?).to be(false)
        end
      end

      describe 'what the service said' do
        let(:reply_text) { "line one\nline two \e[31mred\u0000 #{'x' * 400}" }

        it 'shows it without control characters, and shortened' do
          network(code: 422, reply: { 'detail' => reply_text })
          text = error_text(pay(10_000))

          expect(text).not_to match(/[[:cntrl:]]/)
          expect(text.length).to be < 600
          expect(text).to include('line one line two')
        end

        it 'shows text that is not valid UTF-8 as valid UTF-8' do
          network(code: 502, reply: "bad gateway caf\xE9 \xFF".b)
          response = pay(10_000)

          expect(error_text(response)).to be_valid_encoding
          expect { response.content.first.text.encode('UTF-8') }.not_to raise_error
          expect { JSON.parse(response.content.first.text) }.not_to raise_error
        end

        if kind == :arc
          it 'never shows the API key' do
            network(code: 422, reply: { 'detail' => "rejected for key #{api_key} (again: #{api_key})" })
            response = pay(10_000)

            expect([response.content.first.text, response.structured_content.to_json].join).not_to include(api_key[0, 12])
          end

          [[422, ''], [202, ''], [202, ' ORPHAN']].each do |code, marker|
            it "never shows an API key that an HTTP #{code} repeats in txStatus#{marker}, and keeps the status as it was written" do
              network(code: code, reply: accepted_reply(tx_status: "Seen for #{api_key}#{marker}"))
              response = pay(10_000)

              expect(response.content.first.text.downcase).not_to include(api_key[0, 12])
              expect(error_text(response)).to include("Seen for [redacted]#{marker}")
            end
          end

          it 'never shows the API key when it straddles the cut' do
            network(code: 422, reply: { 'detail' => "#{'x' * (BSV::MCP::Tools::Helpers::MAX_SERVICE_TEXT - 6)}#{api_key}" })
            response = pay(10_000)

            expect(error_text(response)).not_to include(api_key[0, 4])
          end
        end
      end
    end
  end

  describe 'a broadcaster that answers in ways the wire would not' do
    let(:woc_only) { record_requests([{ host: woc_host, body: JSON.generate(coins(100_000)) }]) }

    def broadcaster_answers(response)
      broadcaster = instance_double(BSV::Network::Protocols::Arcade, call: response)
      provider = instance_double(BSV::Network::Provider, protocol_for: broadcaster)
      allow(BSV::Network::Providers::GorillaPool).to receive(:default).and_return(provider)
    end

    it 'still reports it accepted when the reply holds text that is not valid UTF-8' do
      woc_only
      broadcaster_answers(BSV::Network::ProtocolResponse.new(
                            fake_http_response(202, ''),
                            data: { 'txStatus' => 'RECEIVED', 'extraInfo' => "caf\xE9".b, 'detail' => "\xFF".b }
                          ))
      response = pay(10_000)

      expect(response.error?).to be(false)
      expect(response.structured_content).to include(tx_status: 'RECEIVED')
    end

    it 'reports a reply with no HTTP code as not known, as a timeout returned by the protocol will be' do
      woc_only
      broadcaster_answers(BSV::Network::ProtocolResponse.new(nil, http_success: false, error_message: 'transport error: timed out'))
      response = pay(10_000)

      expect(response.structured_content).to include(outcome: 'not_known')
      expect(response.structured_content[:error]).to include(response.structured_content[:txid], 'transport error: timed out')
    end

    it 'reports no reply at all as not known' do
      woc_only
      broadcaster_answers(nil)

      expect(pay(10_000).structured_content).to include(outcome: 'not_known')
    end
  end

  it 'shows a failed UTXO fetch as clean text too, and sends nothing' do
    recorder = record_requests([{ host: woc_host, code: 502, body: "bad gateway \xFF\e[0m".b }])
    response = pay(10_000)

    expect(response.error?).to be(true)
    expect(error_text(response)).to be_valid_encoding
    expect(error_text(response)).not_to match(/[[:cntrl:]]/)
    expect(error_text(response)).to include('UTXO fetch failed (HTTP 502)')
    expect(recorder.requests.map(&:host)).to eq([woc_host])
  end

  it 'builds the same payment twice from the same coins, so a prompt repeat cannot pay twice' do
    recorder = record_network(coins(100_000))
    first, second = Array.new(2) { pay(10_000).structured_content }

    expect(second).to eq(first)
    expect(broadcasts(recorder).length).to eq(2)
  end

  it 'leaves an unexpected failure before sending to mcp, which withholds the detail' do
    recorder = record_network(coins(100_000))
    allow(BSV::Network::Providers::WhatsOnChain).to receive(:default).and_raise('detail that must stay private')
    server = BSV::MCP::Server.build(config)
    request = { jsonrpc: '2.0', id: 1, method: 'tools/call',
                params: { name: 'broadcast_p2pkh', arguments: { wif: wif, to_address: recipient_address, satoshis: 10_000 } } }
    answer = server.handle_json(JSON.generate(request))

    expect(answer).not_to include('detail that must stay private')
    expect(answer).not_to include(wif)
    expect(recorder.requests).to be_empty
  end
end
