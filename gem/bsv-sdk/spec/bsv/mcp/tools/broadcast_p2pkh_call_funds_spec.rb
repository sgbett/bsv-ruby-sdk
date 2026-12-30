# frozen_string_literal: true

require 'spec_helper'

FundsPayment = Struct.new(:response, :recorder, :tx)

# Which coins broadcast_p2pkh spends and what it pays the miners. The fee in
# each example is read off the transaction that reached the broadcaster
# (inputs minus outputs), never off what the tool says it meant to pay.
RSpec.describe BSV::MCP::Tools::BroadcastP2pkh, '.call funds' do
  include_context 'with a broadcast_p2pkh sender'

  let(:fee_model) { BSV::Transaction::FeeModels::SatoshisPerKilobyte.new }
  let(:sender_hash) { private_key.public_key.hash160 }

  def lock_for(hash)
    BSV::Script::Script.p2pkh_lock(hash).to_binary
  end

  # Pays 10,000 (or +satoshis+) from coins worth +values+. The payment holds
  # the response and the transaction that was sent, nil when nothing was.
  def pay_from(*values, satoshis: 10_000, spent: [])
    recorder = record_network(coins(*values, spent: spent))
    response = pay(satoshis)
    FundsPayment.new(response, recorder, sent_transactions(recorder).first)
  end

  # The fee the SDK's model asks for on a transaction of the shape that was sent.
  def model_fee(tx)
    fee_model.compute_fee(tx)
  end

  def expect_paid_in_full(tx)
    expect(fee_of(tx)).to be >= model_fee(tx)
  end

  def expect_nothing_sent(payment)
    expect(payment.response.error?).to be(true)
    expect(broadcasts(payment.recorder)).to be_empty
  end

  describe 'covering the amount and the fee' do
    it 'uses a second coin when the first covers the amount but not the fee, and pays the full fee' do
      payment = pay_from(10_000, 9_000)
      tx = payment.tx

      expect(tx.inputs.map(&:source_satoshis)).to eq([10_000, 9_000])
      expect(fee_of(tx)).to be_between(model_fee(tx), model_fee(tx) + 1)
      expect(tx.outputs.map(&:satoshis).first).to eq(10_000)
    end

    it 'uses both of two coins of exactly the amount' do
      payment = pay_from(10_000, 10_000)
      tx = payment.tx

      expect(tx.inputs.length).to eq(2)
      expect(fee_of(tx)).to be_between(model_fee(tx), model_fee(tx) + 1)
    end

    it 'refuses a single coin that covers the amount and not the fee, and sends nothing' do
      payment = pay_from(10_005)

      expect_nothing_sent(payment)
      expect(error_text(payment.response)).to include('Insufficient funds')
    end

    it 'refuses when every coin together falls short, and sends nothing' do
      payment = pay_from(4_000, 3_000, 2_000)

      expect_nothing_sent(payment)
      expect(error_text(payment.response)).to include('Insufficient funds', 'available: 9000')
    end

    it 'adds coins largest first, and stops once the amount and fee are covered' do
      payment = pay_from(1_000, 50_000, 20_000)
      tx = payment.tx

      expect(tx.inputs.map(&:source_satoshis)).to eq([50_000])
    end

    it 'sends the change back to the sender, with the fee paid in full' do
      payment = pay_from(100_000)
      tx = payment.tx

      expect(tx.outputs.map(&:satoshis).first).to eq(10_000)
      expect(tx.outputs.last.locking_script.to_binary).to eq(lock_for(sender_hash))
      expect(fee_of(tx)).to be_between(model_fee(tx), model_fee(tx) + 1)
    end
  end

  describe 'a payment with no change output' do
    it 'gives change below the dust threshold to the fee' do
      payment = pay_from(10_400)
      tx = payment.tx

      expect(tx.outputs.map(&:satoshis)).to eq([10_000])
      expect(fee_of(tx)).to eq(400)
      expect_paid_in_full(tx)
    end

    it 'sends when the coins cover the amount and the fee of a transaction without change, and no more' do
      fee_without_change = model_fee(pay_from(10_400).tx)
      payment = pay_from(10_000 + fee_without_change)
      tx = payment.tx

      expect(payment.response.error?).to be(false)
      expect(tx.outputs.length).to eq(1)
      expect(fee_of(tx)).to eq(fee_without_change)
    end

    it 'refuses one satoshi short of that' do
      fee_without_change = model_fee(pay_from(10_400).tx)
      payment = pay_from(10_000 + fee_without_change - 1)

      expect_nothing_sent(payment)
    end
  end

  describe 'the dust threshold' do
    let(:fee_with_change) { model_fee(pay_from(100_000).tx) }

    it 'keeps change of exactly 546' do
      payment = pay_from(10_000 + fee_with_change + 546)
      tx = payment.tx

      expect(tx.outputs.map(&:satoshis)).to eq([10_000, 546])
      expect(fee_of(tx)).to be_between(fee_with_change, fee_with_change + 1)
    end

    it 'drops change of 545 into the fee' do
      payment = pay_from(10_000 + fee_with_change + 545)
      tx = payment.tx

      expect(tx.outputs.map(&:satoshis)).to eq([10_000])
      expect(fee_of(tx)).to eq(fee_with_change + 545)
      expect_paid_in_full(tx)
    end
  end

  describe 'coins that WhatsOnChain shows as spent in a pending transaction' do
    it 'never selects one' do
      payment = pay_from(50_000, 40_000, spent: [0])
      tx = payment.tx

      expect(tx.inputs.map(&:source_satoshis)).to eq([40_000])
    end

    it 'does not count one as available' do
      payment = pay_from(50_000, 5_000, spent: [0])

      expect_nothing_sent(payment)
      expect(error_text(payment.response)).to include('available: 5000')
      expect(error_text(payment.response)).not_to include('55000')
    end

    it 'says there are no spendable coins when every coin is marked' do
      payment = pay_from(50_000, 40_000, spent: [0, 1])

      expect_nothing_sent(payment)
      expect(error_text(payment.response)).to include('No spendable coins')
    end

    it 'still spends a coin that carries no mark at all' do
      record_network(coins(100_000).map { |coin| coin.except('isSpentInMempoolTx') })

      expect(pay(10_000).error?).to be(false)
    end
  end

  describe 'an amount that cannot exist' do
    let(:too_much) { BSV::MCP::Tools::BroadcastP2pkh::MAX_SATOSHIS + 1 }

    [1, (2**64) - BSV::MCP::Tools::BroadcastP2pkh::MAX_SATOSHIS, 10**40].each do |excess|
      it "fails the maximum plus #{excess} as insufficient funds before building anything, without repeating it" do
        amount = BSV::MCP::Tools::BroadcastP2pkh::MAX_SATOSHIS + excess
        allow(BSV::Transaction::Tx).to receive(:new).and_call_original
        payment = pay_from(100_000, satoshis: amount)

        expect_nothing_sent(payment)
        expect(error_text(payment.response)).to include('Insufficient funds')
        expect(error_text(payment.response)).not_to include(amount.to_s)
        expect(BSV::Transaction::Tx).not_to have_received(:new)
      end
    end

    it 'refuses it on a direct call even when a coin is large enough to cover it' do
      amount = BSV::MCP::Tools::BroadcastP2pkh::MAX_SATOSHIS + 1
      payment = pay_from(amount + 1_000_000, satoshis: amount)

      expect_nothing_sent(payment)
      expect(error_text(payment.response)).to include('Insufficient funds')
    end

    it 'puts the maximum in the schema' do
      amount = described_class.input_schema.to_h[:properties][:satoshis]

      expect(amount).to include(minimum: 1, maximum: 2_100_000_000_000_000)
    end

    it 'is refused by the server, without a request, and the answer stays short' do
      recorder = record_network(coins(100_000))
      server = BSV::MCP::Server.build(config)
      request = { jsonrpc: '2.0', id: 1, method: 'tools/call',
                  params: { name: 'broadcast_p2pkh',
                            arguments: { wif: wif, to_address: recipient_address, satoshis: 10**1_000 } } }
      answer = server.handle_json(JSON.generate(request))

      expect(recorder.requests).to be_empty
      expect(answer).not_to include(wif)
      expect(answer.length).to be < 2_000
    end
  end
end
