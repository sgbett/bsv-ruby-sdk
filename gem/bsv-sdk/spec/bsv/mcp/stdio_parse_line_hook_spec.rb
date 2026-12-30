# frozen_string_literal: true

require 'spec_helper'

RSpec.describe BSV::MCP::StdioParseLineHook do
  it 'accepts the mcp transport, which has the private parse_line' do
    expect { described_class.verify!(MCP::Server::Transports::StdioTransport) }.not_to raise_error
  end

  it 'refuses a transport whose parse_line has gone, saying why' do
    renamed = Class.new { def read_line; end }

    expect { described_class.verify!(renamed) }.to raise_error(NotImplementedError, /parse_line.*repeated-key check/m)
  end

  it 'refuses a transport whose parse_line is public' do
    public_one = Class.new { def parse_line(_line); end }

    expect { described_class.verify!(public_one) }.to raise_error(NotImplementedError)
  end
end
