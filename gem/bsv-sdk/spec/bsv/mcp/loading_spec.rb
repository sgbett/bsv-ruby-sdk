# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'

# rubocop:disable-next RSpec/DescribeClass
RSpec.describe 'BSV::MCP loading' do
  let(:lib) { File.expand_path('../../../lib', __dir__) }

  # A fresh process, so nothing another example loaded can hide a missing require.
  def ruby_output(code)
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, '-I', lib, '-e', code)
    expect(status).to be_success, stderr
    stdout.strip
  end

  %w[GenerateKey DecodeTx FetchUtxos FetchTx CheckBalance BroadcastP2pkh].each do |tool|
    it "loads #{tool} on its own" do
      expect(ruby_output("require 'bsv-sdk'; puts BSV::MCP::Tools::#{tool}.tool_name")).to match(/\A[a-z_0-9]+\z/)
    end
  end

  it 'does not load mcp when bsv-sdk is required' do
    expect(ruby_output("require 'bsv-sdk'; puts defined?(::MCP).inspect")).to eq('nil')
  end
end
