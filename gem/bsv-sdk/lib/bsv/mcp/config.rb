# frozen_string_literal: true

require 'uri'

module BSV
  module MCP
    # Configuration parsed from environment variables for the MCP server.
    #
    # A setting that is wrong stops the server at startup (see {Error}) rather
    # than quietly running on a network or endpoint the operator did not mean.
    # A configuration is frozen once built.
    #
    # Environment variables:
    #   BSV_NETWORK     — 'mainnet' or 'testnet', or 'main' or 'test' (default: 'mainnet')
    #   BSV_ARC_URL     — optional ARC endpoint, used only for calls on +BSV_NETWORK+
    #   BSV_ARC_API_KEY — optional ARC bearer token, sent only to +BSV_ARC_URL+
    #
    # A blank +BSV_ARC_URL+ or +BSV_ARC_API_KEY+ counts as unset; a blank
    # +BSV_NETWORK+ is an error, since it may be a +testnet+ that failed to fill in.
    class Config
      # Raised for a setting that is not usable. The message names the variable
      # and never repeats its value.
      class Error < StandardError; end

      MAINNET = 'mainnet'
      TESTNET = 'testnet'
      VALID_NETWORKS = [MAINNET, TESTNET].freeze
      NETWORK_NAMES = {
        'mainnet' => MAINNET, 'main' => MAINNET,
        'testnet' => TESTNET, 'test' => TESTNET
      }.freeze

      attr_reader :network, :arc_url, :arc_api_key

      # @raise [Error] when a setting is not usable
      def initialize(network: nil, arc_url: nil, arc_api_key: nil)
        network = ENV.fetch('BSV_NETWORK', nil) if network.nil?
        @network = resolve_network(text(network, 'BSV_NETWORK'))
        @arc_api_key = resolve_arc_api_key(presence(arc_api_key || ENV.fetch('BSV_ARC_API_KEY', nil), 'BSV_ARC_API_KEY'))
        @arc_url = resolve_arc_url(presence(arc_url || ENV.fetch('BSV_ARC_URL', nil), 'BSV_ARC_URL'), @arc_api_key)
        freeze
      end

      def mainnet?
        @network == MAINNET
      end

      def testnet?
        @network == TESTNET
      end

      # The key is never shown: a configuration ends up in logs and failure output.
      def inspect
        "#<#{self.class.name} network=#{network.inspect} arc_url=#{arc_url.inspect} " \
          "arc_api_key=#{arc_api_key ? '[REDACTED]' : 'nil'}>"
      end

      private

      # The setting as a String, refused when it is not valid text: +strip+ and
      # the comparisons after it raise on invalid UTF-8, with a backtrace.
      def text(value, name)
        return if value.nil?

        string = value.to_s
        raise Error, "#{name} must be valid UTF-8 text" unless string.valid_encoding?

        string
      end

      def presence(value, name)
        stripped = text(value, name)&.strip
        stripped.freeze unless stripped.nil? || stripped.empty?
      end

      # The key goes into an Authorization header. With a newline in it the
      # request fails before anything is sent, yet the payment would be reported
      # as not known, as if it might have gone out. No real key holds the other
      # characters refused here.
      def resolve_arc_api_key(key)
        return if key.nil?
        return key if key.match?(/\A[\x21-\x7e]+\z/)

        raise Error, 'BSV_ARC_API_KEY must hold only printable ASCII characters, without spaces'
      end

      def resolve_network(value)
        return MAINNET if value.nil?

        NETWORK_NAMES.fetch(value.to_s.strip.downcase) do
          raise Error, "BSV_NETWORK must be one of #{NETWORK_NAMES.keys.join(', ')}"
        end
      end

      def resolve_arc_url(url, api_key)
        return if url.nil?

        problem = arc_url_problem(url, api_key)
        raise Error, "BSV_ARC_URL #{problem}" if problem

        url
      end

      def arc_url_problem(url, api_key)
        return 'must not contain template braces' if url.match?(/[{}]/)

        uri = parse_uri(url)
        return 'must be an absolute http or https URL with a host' unless uri.is_a?(URI::HTTP) && uri.host.to_s != ''
        return 'must have a port from 1 to 65535' unless (1..65_535).cover?(uri.port)
        return 'must not contain a login' if uri.userinfo
        return 'must not contain a query or fragment' if uri.query || uri.fragment
        return 'must leave out the /v1 path, which is added for you' if uri.path.match?(%r{/v1/*\z}i)

        'must use https when BSV_ARC_API_KEY is set' if api_key && uri.scheme != 'https'
      end

      # URI::InvalidURIError quotes the whole URL, so it is never allowed to escape.
      def parse_uri(url)
        URI.parse(url)
      rescue URI::InvalidURIError
        nil
      end
    end
  end
end
