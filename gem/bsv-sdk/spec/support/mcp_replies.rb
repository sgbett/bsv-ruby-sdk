# frozen_string_literal: true

require 'json'

# Replies for a recorded broadcaster. The transaction is not known until the
# tool has built and signed it, so a reply that must name it works it out from
# the request, as a real broadcaster does.
module McpReplies
  module_function

  # The display-order txid of the transaction a broadcast request carries.
  def txid_in(http_request)
    BSV::Transaction::Tx.from_ef_hex(JSON.parse(http_request.body)['rawTx']).txid_hex
  end

  # The current reply format, +{ txid, status, txStatus }+, naming the
  # transaction that was sent. A +nil+ +tx_status+ leaves the field out, and
  # +extra+ adds fields.
  def accepted_reply(tx_status: 'RECEIVED', **extra)
    lambda do |http_request|
      fields = { 'txid' => txid_in(http_request), 'status' => 202, 'txStatus' => tx_status }
      JSON.generate(fields.merge(extra.transform_keys(&:to_s)).compact)
    end
  end
end

RSpec.configure do |config|
  config.include McpReplies
end
