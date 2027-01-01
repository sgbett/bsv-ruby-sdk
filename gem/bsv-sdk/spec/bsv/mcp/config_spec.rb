# frozen_string_literal: true

require 'spec_helper'
require 'pp'

RSpec.describe BSV::MCP::Config do
  def config_error(**settings)
    described_class.new(**settings)
    nil
  rescue described_class::Error => e
    e
  end

  describe 'defaults' do
    subject(:config) { described_class.new }

    it 'defaults network to mainnet' do
      expect(config.network).to eq('mainnet')
    end

    it 'reports mainnet?' do
      expect(config.mainnet?).to be true
    end

    it 'reports testnet? as false' do
      expect(config.testnet?).to be false
    end

    it 'has nil arc_url by default' do
      expect(config.arc_url).to be_nil
    end

    it 'has nil arc_api_key by default' do
      expect(config.arc_api_key).to be_nil
    end
  end

  describe 'BSV_NETWORK env var' do
    {
      'mainnet' => 'mainnet', 'main' => 'mainnet', 'MAINNET' => 'mainnet', ' Main ' => 'mainnet',
      'testnet' => 'testnet', 'test' => 'testnet', 'TestNet' => 'testnet', "\ttest\n" => 'testnet'
    }.each do |value, expected|
      it "reads #{value.inspect} as #{expected}" do
        with_env('BSV_NETWORK' => value) do
          expect(described_class.new.network).to eq(expected)
        end
      end
    end

    it 'reports testnet? true and mainnet? false for testnet' do
      with_env('BSV_NETWORK' => 'testnet') do
        config = described_class.new
        expect([config.testnet?, config.mainnet?]).to eq([true, false])
      end
    end

    ['unknown', 'regtest', '', '   ', 'main net'].each do |value|
      it "refuses #{value.inspect}" do
        with_env('BSV_NETWORK' => value) do
          expect { described_class.new }.to raise_error(described_class::Error, /\ABSV_NETWORK must be one of/)
        end
      end
    end

    it 'does not repeat the value in the error' do
      with_env('BSV_NETWORK' => 'sekrit-network') do
        expect(config_error.message).not_to include('sekrit')
      end
    end
  end

  describe 'ARC env vars' do
    it 'reads BSV_ARC_URL' do
      with_env('BSV_ARC_URL' => 'https://arc.example.com') do
        expect(described_class.new.arc_url).to eq('https://arc.example.com')
      end
    end

    it 'reads BSV_ARC_API_KEY' do
      with_env('BSV_ARC_API_KEY' => 'secret') do
        expect(described_class.new.arc_api_key).to eq('secret')
      end
    end

    it 'removes surrounding whitespace' do
      with_env('BSV_ARC_URL' => " https://arc.example.com\n", 'BSV_ARC_API_KEY' => "  secret\t") do
        config = described_class.new
        expect([config.arc_url, config.arc_api_key]).to eq(%w[https://arc.example.com secret])
      end
    end

    it 'counts blank values as unset' do
      with_env('BSV_ARC_URL' => '', 'BSV_ARC_API_KEY' => '  ') do
        config = described_class.new
        expect([config.arc_url, config.arc_api_key]).to eq([nil, nil])
      end
    end

    it 'accepts an http URL without a key' do
      expect(described_class.new(arc_url: 'http://localhost:9090').arc_url).to eq('http://localhost:9090')
    end

    it 'accepts a path, other than one ending in /v1' do
      expect(described_class.new(arc_url: 'https://arc.example.com/api/arc').arc_url).to eq('https://arc.example.com/api/arc')
    end
  end

  describe 'a BSV_ARC_URL that is refused' do
    {
      'a relative URL' => ['arc.example.com/path', /absolute http or https URL/],
      'a URL with no host' => ['https:///path', /absolute http or https URL/],
      'another scheme' => ['ftp://arc.example.com', /absolute http or https URL/],
      'text that is not a URL' => ['not a url', /absolute http or https URL/],
      'port 0' => ['https://arc.example.com:0', /a port from 1 to 65535/],
      'a port above 65535' => ['https://arc.example.com:65536', /a port from 1 to 65535/],
      'a login' => ['https://user:pass@arc.example.com', /must not contain a login/],
      'an empty password' => ['https://user:@arc.example.com', /must not contain a login/],
      'a query' => ['https://arc.example.com?key=abc', /query or fragment/],
      'an empty query' => ['https://arc.example.com/?', /query or fragment/],
      'a fragment' => ['https://arc.example.com/#frag', /query or fragment/],
      'template braces' => ['https://arc.example.com/{network}', /template braces/],
      'a /v1 path' => ['https://arc.example.com/v1', %r{leave out the /v1}],
      'a /v1/ path' => ['https://arc.example.com/api/v1/', %r{leave out the /v1}],
      'a /V1 path' => ['https://arc.example.com/V1', %r{leave out the /v1}],
      'a /v1// path' => ['https://arc.example.com/v1//', %r{leave out the /v1}],
      'a path ending in /V1/' => ['https://arc.example.com/api/V1/', %r{leave out the /v1}]
    }.each do |description, (url, message)|
      it "refuses #{description}" do
        with_env('BSV_ARC_URL' => url) do
          expect { described_class.new }.to raise_error(described_class::Error, message)
        end
      end

      it "does not repeat #{description} in the error" do
        expect(config_error(arc_url: url).message).to match(/\ABSV_ARC_URL /).and(satisfy { |m| !m.include?(url) })
      end
    end

    ['https://arc.example.com:1', 'https://arc.example.com:65535', 'https://arc.example.com:'].each do |url|
      it "accepts the port in #{url}" do
        expect(config_error(arc_url: url)).to be_nil
      end
    end

    it 'leaves a longer path that merely starts with /v1 alone' do
      expect(config_error(arc_url: 'https://arc.example.com/v1/tx')).to be_nil
    end

    it 'refuses an http URL when a key is set' do
      error = config_error(arc_url: 'http://arc.example.com', arc_api_key: 'secret')
      expect(error.message).to eq('BSV_ARC_URL must use https when BSV_ARC_API_KEY is set')
    end

    it 'leaves no cause that quotes the URL' do
      expect(config_error(arc_url: 'https://exa mple.com/secret-path').cause).to be_nil
    end
  end

  describe 'a BSV_ARC_API_KEY that is refused' do
    ["k3y\ns3cret", 'k3y s3cret', "k3y\u00e9", "k3y\ts3cret", "k3y\u0000s3cret", "k3y\u200bs3cret"].each do |key|
      it "refuses #{key.inspect}, and never repeats it" do
        error = config_error(arc_url: 'https://arc.example.com', arc_api_key: key)

        expect(error.message).to eq('BSV_ARC_API_KEY must hold only printable ASCII characters, without spaces')
      end
    end

    it 'accepts a key once the whitespace around it is trimmed' do
      expect(described_class.new(arc_api_key: "  k3y-s3cret\n").arc_api_key).to eq('k3y-s3cret')
    end
  end

  describe 'a setting that is not valid UTF-8' do
    {
      'BSV_NETWORK' => "\xFFmain",
      'BSV_ARC_URL' => "https://arc.example.com/\xFF",
      'BSV_ARC_API_KEY' => "k3y\xFF"
    }.each do |variable, value|
      it "stops with an error naming #{variable}, not a backtrace" do
        with_env(variable => value.dup.force_encoding(Encoding::UTF_8)) do
          expect { described_class.new }.to raise_error(described_class::Error, "#{variable} must be valid UTF-8 text")
        end
      end
    end
  end

  describe 'keyword overrides' do
    it 'prefers keyword network over env var' do
      with_env('BSV_NETWORK' => 'testnet') do
        config = described_class.new(network: 'mainnet')
        expect(config.network).to eq('mainnet')
      end
    end

    it 'prefers keyword arc_url over env var' do
      with_env('BSV_ARC_URL' => 'https://env.example.com') do
        config = described_class.new(arc_url: 'https://override.example.com')
        expect(config.arc_url).to eq('https://override.example.com')
      end
    end

    it 'applies the same checks to a keyword' do
      expect { described_class.new(network: 'bogus') }.to raise_error(described_class::Error, /BSV_NETWORK/)
    end

    it 'refuses false as a network instead of taking it as not given' do
      with_env('BSV_NETWORK' => 'mainnet') do
        expect { described_class.new(network: false) }.to raise_error(described_class::Error, /BSV_NETWORK/)
      end
    end
  end

  describe 'immutability' do
    subject(:config) { described_class.new(arc_url: 'https://arc.example.com', arc_api_key: 'secret') }

    it 'is frozen' do
      expect(config).to be_frozen
    end

    it 'cannot be changed through its settings' do
      expect([config.network, config.arc_url, config.arc_api_key]).to all(be_frozen)
    end
  end

  describe 'showing a configuration' do
    subject(:config) { described_class.new(network: 'testnet', arc_url: 'https://arc.example.com', arc_api_key: 'k3y-s3cret') }

    it 'hides the key from inspect' do
      expect(config.inspect).not_to include('k3y-s3cret')
    end

    it 'hides the key from pp' do
      expect(config.pretty_inspect).not_to include('k3y-s3cret')
    end

    it 'hides the key from to_s' do
      expect(config.to_s).not_to include('k3y-s3cret')
    end

    it 'still shows the network and URL' do
      expect(config.inspect).to include('testnet', 'https://arc.example.com')
    end

    it 'says when there is no key' do
      expect(described_class.new.inspect).to include('arc_api_key=nil')
    end
  end
end
