# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'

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

  # The class definition has to make the call itself, so this runs it in a
  # fresh process against an mcp whose parse_line has been renamed.
  it 'stops the strict transport from being defined when mcp has renamed parse_line' do
    lib = File.expand_path('../../../lib', __dir__)
    code = <<~RUBY
      require 'mcp'
      MCP::Server::Transports::StdioTransport.send(:remove_method, :parse_line)
      require 'bsv-sdk'
      begin
        BSV::MCP::StrictStdioTransport
        puts 'defined'
      rescue NotImplementedError => e
        puts e.message
      end
    RUBY
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-I', lib, '-e', code)

    expect(status).to be_success, stderr
    expect(stdout).to match(/parse_line.*repeated-key check/m)
  end
end
