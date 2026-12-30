# frozen_string_literal: true

module WhatsOnChainSpecSupport
  # The plan behind WOC_API_KEY allows 5 requests a second.
  REQUEST_INTERVAL = 0.25
end

# Spacing examples spaces requests only while each example makes exactly one request.
RSpec.shared_context 'with a WhatsOnChain API key' do
  let(:api_key) { ENV.fetch('WOC_API_KEY', '') }

  before do
    if api_key.empty?
      raise 'WOC_API_KEY is required but empty or unset' if ENV['WOC_API_KEY_REQUIRED'] == 'true'

      skip 'set WOC_API_KEY to run'
    end

    sleep WhatsOnChainSpecSupport::REQUEST_INTERVAL
  end
end
