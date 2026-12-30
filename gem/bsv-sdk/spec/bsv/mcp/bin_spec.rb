# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'

# rubocop:disable-next RSpec/DescribeClass
RSpec.describe 'bin/bsv-mcp' do
  let(:program) { File.expand_path('../../../bin/bsv-mcp', __dir__) }

  def run_program(env)
    base = { 'BSV_NETWORK' => nil, 'BSV_ARC_URL' => nil, 'BSV_ARC_API_KEY' => nil }
    Open3.capture3(base.merge(env), RbConfig.ruby, program, stdin_data: '')
  end

  [
    [{ 'BSV_NETWORK' => 'regtest' }, 'BSV_NETWORK'],
    [{ 'BSV_NETWORK' => '' }, 'BSV_NETWORK'],
    [{ 'BSV_ARC_URL' => 'https://u:p@arc.example.com' }, 'BSV_ARC_URL'],
    [{ 'BSV_ARC_URL' => 'http://arc.example.com', 'BSV_ARC_API_KEY' => 'k3y-s3cret' }, 'BSV_ARC_URL']
  ].each do |env, variable|
    it "exits 1 with one line on stderr naming #{variable}, for #{env.keys.join(' and ')}" do
      stdout, stderr, status = run_program(env)

      expect([stdout, status.exitstatus]).to eq(['', 1])
      expect(stderr.lines.size).to eq(1)
      expect(stderr).to start_with("bsv-mcp: #{variable} ")
    end
  end

  it 'answers invalid UTF-8 in a setting with the one line, not a backtrace' do
    stdout, stderr, status = run_program('BSV_NETWORK' => "\xFFmain".dup.force_encoding(Encoding::BINARY))

    expect([stdout, status.exitstatus]).to eq(['', 1])
    expect(stderr).to eq("bsv-mcp: BSV_NETWORK must be valid UTF-8 text\n")
  end

  it 'never prints the value of a setting it refuses' do
    _stdout, stderr, = run_program('BSV_ARC_URL' => 'https://u:hunter2@arc.example.com')

    expect(stderr).not_to include('hunter2')
  end

  it 'starts when the settings are good' do
    stdout, _stderr, status = run_program('BSV_NETWORK' => 'test')

    expect([stdout, status.exitstatus]).to eq(['', 0])
  end
end
