# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # What became of a transaction that was sent to a broadcaster.
      #
      # A payment that went out cannot be assumed lost, so the answer is one of
      # three: +:accepted+, +:rejected+ (the broadcaster refused it this time,
      # which does not settle an earlier +:not_known+ for the same txid) or
      # +:not_known+ (it may well have been broadcast, and a retry can pay
      # twice). Anything not clearly one of the first two is the third.
      module BroadcastOutcome
        # +reason+ is fixed text. +service_text+ is the broadcaster's own
        # words, unchecked: it may be invalid UTF-8 or carry control
        # characters, and must be cleaned before it is shown.
        Outcome = Data.define(:kind, :tx_status, :reason, :service_text)

        # The +txStatus+ values that mean the broadcaster has taken the
        # transaction on.
        ACCEPTED_STATUSES = %w[
          RECEIVED STORED QUEUED ANNOUNCED_TO_NETWORK REQUESTED_BY_NETWORK
          SENT_TO_NETWORK ACCEPTED_BY_NETWORK SEEN_ON_NETWORK SEEN_MULTIPLE_NODES
          STUMP_PROCESSING MINED CONFIRMED IMMUTABLE SUCCESS
        ].freeze

        # The +txStatus+ values that are final refusals. ARC's own failure list
        # (+Protocols::ARC::REJECTED_STATUSES+) is longer, and is left out
        # here on purpose: its state diagram lets +DOUBLE_SPEND_ATTEMPTED+
        # become +MINED+, an orphan status become +SEEN_ON_NETWORK+ and a
        # transaction in a stale block be mined again, so those may yet be
        # accepted, and calling them rejected could lead a caller to pay twice.
        REJECTED_STATUSES = %w[REJECTED INVALID MALFORMED].freeze

        # Statuses that are not final, other than an orphan marker, which is
        # checked separately because it may sit in +extraInfo+ too.
        UNSETTLED_STATUSES = %w[DOUBLE_SPEND_ATTEMPTED MINED_IN_STALE_BLOCK].freeze

        # 4xx codes that do not show the payment was refused: 408 and 499 are
        # timeouts that a gateway in front of the broadcaster can return, and
        # ARC answers 409 for its catch-all "Generic error".
        NOT_A_REFUSAL_CODES = [408, 409, 499].freeze

        # Read the broadcaster's reply from its HTTP code and +txStatus+ here,
        # in one place, because +Protocols::Arcade+ does not check +txStatus+
        # and +Protocols::ARC+'s message for a rejected 2xx can be "OK".
        # Once #931 moves this into the protocols, this goes with it.
        #
        # Never raises: it runs after the transaction was sent, when nothing
        # may escape without the txid.
        #
        # @param reply [BSV::Network::ProtocolResponse, nil] one with no HTTP
        #   code when the connection dropped or timed out
        # @param dtxid_hex [String] the transaction that was sent
        # @return [Outcome]
        def self.classify(reply, dtxid_hex)
          return not_known('the broadcast call returned nothing') if reply.nil?

          data = reply.data.is_a?(Hash) ? reply.data : {}
          code = reply.code.to_i
          return not_known('the reply named a different transaction') if names_another?(data['txid'], dtxid_hex)
          return not_known('no HTTP reply from the broadcaster', reply.message) if code.zero?
          return classify_client_error(reply, data, code) if (400..499).cover?(code)
          return not_known("the broadcaster answered HTTP #{code}", reply.message) unless (200..299).cover?(code)

          classify_status(reply, data)
        end

        # A 4xx is a refusal only when nothing in the reply contradicts it: the
        # code is not one of {NOT_A_REFUSAL_CODES}, there is no orphan marker,
        # and +txStatus+ is empty or an outright refusal. Any other status,
        # recognised or not, padded or not, means it may be on its way.
        # @api private
        def self.classify_client_error(reply, data, code)
          shown_status = data['txStatus'].to_s.b
          tx_status = shown_status.upcase
          refusing_status = tx_status.empty? || REJECTED_STATUSES.include?(tx_status)
          contradicted = NOT_A_REFUSAL_CODES.include?(code) || orphan_marked?(tx_status, data['extraInfo']) || !refusing_status
          return rejected(reply.message) unless contradicted

          not_known("the broadcaster answered HTTP #{code}, which does not clearly refuse the payment",
                    tx_status.empty? ? reply.message : "txStatus #{shown_status}")
        end
        private_class_method :classify_client_error

        # @api private
        def self.classify_status(reply, data)
          shown_status = data['txStatus'].to_s.b
          tx_status = shown_status.upcase
          return not_known('the status is not final and can still change', "txStatus #{shown_status}") if unsettled?(tx_status, data['extraInfo'])
          return rejected("txStatus #{tx_status}") if REJECTED_STATUSES.include?(tx_status)

          accepted = ACCEPTED_STATUSES.find { |status| status == tx_status }
          return Outcome.new(kind: :accepted, tx_status: accepted, reason: nil, service_text: nil) if accepted && reply.http_success?

          not_known('the txStatus is missing or not recognised', shown_status)
        end
        private_class_method :classify_status

        # An orphan marker in either field, as +Protocols::ARC+ looks for, or
        # a status that can still change. It wins over an accepted +txStatus+.
        # @api private
        def self.unsettled?(tx_status, extra_info)
          UNSETTLED_STATUSES.include?(tx_status) || orphan_marked?(tx_status, extra_info)
        end
        private_class_method :unsettled?

        # @api private
        def self.orphan_marked?(tx_status, extra_info)
          marker = BSV::Network::Protocols::ARC::ORPHAN_MARKER
          tx_status.include?(marker) || extra_info.to_s.b.upcase.include?(marker)
        end
        private_class_method :orphan_marked?

        # @api private
        def self.names_another?(named, dtxid_hex)
          !named.nil? && named.to_s.b.downcase != dtxid_hex
        end
        private_class_method :names_another?

        # @api private
        def self.rejected(service_text)
          Outcome.new(kind: :rejected, tx_status: nil, reason: 'the broadcaster refused it', service_text: service_text)
        end
        private_class_method :rejected

        # @api private
        def self.not_known(reason, service_text = nil)
          Outcome.new(kind: :not_known, tx_status: nil, reason: reason, service_text: service_text)
        end
        private_class_method :not_known
      end
    end
  end
end
