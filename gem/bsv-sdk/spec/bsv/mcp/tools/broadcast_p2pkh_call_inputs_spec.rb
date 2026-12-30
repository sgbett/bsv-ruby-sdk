# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BSV::MCP::Tools::BroadcastP2pkh, '.call' do
  include_context 'with a broadcast_p2pkh sender'

  let(:testnet_wif) { private_key.to_wif(network: :testnet) }
  let(:testnet_address) { BSV::Primitives::Base58.check_encode(recipient_hash, prefix: "\x6f".b) }
  let!(:recorder) { record_network(coins(100_000)) }

  def address_with(prefix, hash = recipient_hash)
    BSV::Primitives::Base58.check_encode(hash, prefix: prefix)
  end

  # Nothing of the input may come back, whichever way a client reads the error.
  def expect_refused(response, input)
    expect(response.error?).to be(true)
    expect(recorder.requests).to be_empty
    shown = [response.content.first.text, response.structured_content.to_json].join
    fragments = input.to_s.scan(/.{1,8}/)
    expect(fragments.reject { |fragment| fragment.strip.empty? }.select { |fragment| shown.include?(fragment) }).to be_empty
  end

  {
    'a mainnet P2SH address' => "\x05",
    'a testnet P2SH address' => "\xc4",
    'a testnet address on a mainnet call' => "\x6f",
    'an unknown version byte' => "\x42"
  }.each do |label, prefix|
    it "refuses #{label} as the recipient" do
      address = address_with(prefix.b)

      expect_refused(pay(10_000, recipient: address), address)
    end
  end

  it 'refuses a mainnet address on a testnet call' do
    expect_refused(pay(10_000, recipient: recipient_address, network: 'testnet', wif: testnet_wif), recipient_address)
  end

  it 'refuses a testnet WIF on a mainnet call' do
    expect_refused(pay(10_000, wif: testnet_wif), testnet_wif)
  end

  it 'refuses a mainnet WIF on a testnet call' do
    expect_refused(pay(10_000, recipient: testnet_address, network: 'testnet'), wif)
  end

  it 'refuses a recipient hash that is one byte too long' do
    address = address_with("\x00".b, "#{recipient_hash}\x00".b)

    expect_refused(pay(10_000, recipient: address), address)
  end

  it 'refuses a recipient hash that is one byte too short' do
    address = address_with("\x00".b, recipient_hash[0, 19])

    expect_refused(pay(10_000, recipient: address), address)
  end

  # Script.p2pkh_lock takes any 20-byte string for a raw hash, so a recipient
  # that reached it undecoded would be paid to those twenty characters.
  it 'refuses a twenty-character recipient that is not an address' do
    twenty = 'x' * 20

    expect_refused(pay(10_000, recipient: twenty), twenty)
  end

  it 'refuses a WIF given as the recipient' do
    expect_refused(pay(10_000, recipient: wif), wif)
  end

  it 'refuses an address given as the WIF' do
    expect_refused(pay(10_000, wif: recipient_address), recipient_address)
  end

  it 'refuses a recipient with a wrong checksum' do
    address = recipient_address.dup
    address[-1] = address[-1] == '2' ? '3' : '2'

    expect_refused(pay(10_000, recipient: address), address)
  end

  it 'refuses a WIF with a wrong checksum' do
    broken = wif.dup
    broken[-1] = broken[-1] == '2' ? '3' : '2'

    expect_refused(pay(10_000, wif: broken), broken)
  end

  it 'refuses a non-ASCII character in the recipient' do
    address = "#{recipient_address[0..-2]}é"

    expect_refused(pay(10_000, recipient: address), address)
  end

  it 'refuses a non-ASCII character in the WIF' do
    broken = "#{wif[0..-2]}é"

    expect_refused(pay(10_000, wif: broken), broken)
  end

  it 'refuses over-long input without decoding it' do
    long = '1' * 5_000
    allow(BSV::Primitives::Base58).to receive(:decode).and_call_original

    expect_refused(pay(10_000, recipient: long), long)
    expect(BSV::Primitives::Base58).not_to have_received(:decode).with(long)
  end

  it 'refuses input that is not a string' do
    expect_refused(pay(10_000, wif: nil), 'nil')
  end

  it 'refuses a key that is out of range' do
    zero_key = BSV::Primitives::Base58.check_encode(("\x00".b * 32) + "\x01".b, prefix: "\x80".b)

    expect_refused(pay(10_000, wif: zero_key), zero_key)
  end

  it 'gives the same fixed text however the input is wrong' do
    one = error_text(pay(10_000, recipient: 'x' * 20))
    other = error_text(pay(10_000, recipient: address_with("\x05".b)))

    expect(one).to eq(other)
  end

  it 'locks the payment to the address\'s own hash' do
    pay(10_000)

    payment = sent_transactions(recorder).first.outputs.first
    expect(payment.locking_script.to_binary).to eq(BSV::Script::Script.p2pkh_lock(recipient_hash).to_binary)
  end

  it 'pays a testnet address on a testnet call' do
    testnet_recorder = record_network(coins(100_000), network: 'testnet')
    response = pay(10_000, recipient: testnet_address, wif: testnet_wif, network: 'testnet')

    expect(response.error?).to be(false)
    expect(sent_transactions(testnet_recorder).first.outputs.first.locking_script.to_binary)
      .to eq(BSV::Script::Script.p2pkh_lock(recipient_hash).to_binary)
  end
end
