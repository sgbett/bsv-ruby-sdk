# frozen_string_literal: true

# A developer's own BSV_* settings must not change what an MCP example sees.
RSpec.configure do |config|
  config.around(file_path: %r{spec/bsv/mcp/}) do |example|
    WithEnv.with_env('BSV_NETWORK' => nil, 'BSV_ARC_URL' => nil, 'BSV_ARC_API_KEY' => nil) { example.run }
  end
end
