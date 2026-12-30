# frozen_string_literal: true

require 'json'

module BSV
  module MCP
    # Finds a repeated key anywhere in a JSON request.
    #
    # +json+ before 3 lets the last copy of a repeated key win without a word,
    # so a request could carry two values of +network+ and run on the one a
    # reader of the first would not expect. +json+ 3 refuses it by itself. On
    # 2.x the +allow_duplicate_key+ option is ignored before 2.13, and 2.19.2,
    # the gemspec's floor, is the release that fixes a CVE in it.
    module RepeatedKeys
      # @param raw [String] a JSON request
      # @return [Boolean] true when a key is repeated, or the JSON cannot be read
      def self.in?(raw)
        JSON.parse(raw, allow_duplicate_key: false)
        false
      rescue JSON::ParserError, EncodingError
        true
      end
    end

    # An MCP server that refuses a request which could run on a network the
    # caller did not mean, before any tool runs:
    #
    # - a +network+ beside +arguments+, where +mcp+ would not look for it, and
    # - a key repeated in the JSON (see {RepeatedKeys}).
    #
    # A refused repeated key is answered as unreadable JSON, whole batch included.
    class StrictServer < ::MCP::Server
      STRAY_NETWORK = 'network belongs inside arguments, not beside them'

      def initialize(tools: [], **options)
        super
        # The one public hook that sees the params of every tools/list and
        # tools/call, a batched one included, before the tool is resolved.
        tools_list_handler do |params|
          raise ::MCP::Server::RequestHandlerError.new(STRAY_NETWORK, nil, error_type: :invalid_params) if stray_network?(params)

          tools
        end
      end

      def handle_json(request, **)
        super(RepeatedKeys.in?(request) ? '' : request, **)
      end

      private

      def stray_network?(params)
        params.is_a?(Hash) && params.key?(:network)
      end
    end

    # The check on the stdio route works by overriding a private method of
    # +mcp+. If a later +mcp+ renames it, the override would never run and a
    # repeated key would pass unseen on +json+ 2.x, so the class below refuses
    # to be defined instead.
    module StdioParseLineHook
      MISSING = 'mcp no longer has the private parse_line on its stdio transport, ' \
                'which the repeated-key check overrides; without it the check would silently stop ' \
                'working on json 2.x. Update StrictStdioTransport for this mcp release.'

      # @param transport_class [Class]
      # @raise [NotImplementedError] unless +transport_class+ has a private +parse_line+
      def self.verify!(transport_class)
        return if transport_class.private_method_defined?(:parse_line)

        raise NotImplementedError, MISSING
      end
    end

    # The stdio transport parses a frame for itself and only hands it to
    # {StrictServer#handle_json} when that parse fails, so it needs the same
    # check. Returning nil is how +mcp+'s own parse_line, which is private,
    # sends a frame down that second route.
    StdioParseLineHook.verify!(::MCP::Server::Transports::StdioTransport)

    class StrictStdioTransport < ::MCP::Server::Transports::StdioTransport
      private

      def parse_line(line)
        RepeatedKeys.in?(line) ? nil : super
      end
    end
  end
end
