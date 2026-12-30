# frozen_string_literal: true

# What a refused request must look like to a client: an error, no request
# made, and no part of the input anywhere in the response, in the text or in
# the structured content. Input shorter than eight characters is not checked
# for, since a fragment that short can match ordinary words.
module McpRefusal
  def expect_refused(response, input, recorder)
    expect(response.error?).to be(true)
    expect(recorder.requests).to be_empty
    shown = [response.content.first.text, response.structured_content.to_json].join
    fragments = input.to_s.scan(/.{8}/)
    expect(fragments.select { |fragment| shown.include?(fragment) }).to be_empty
  end
end

RSpec.configure do |config|
  config.include McpRefusal
end
