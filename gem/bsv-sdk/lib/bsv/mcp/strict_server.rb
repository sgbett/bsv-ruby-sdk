# frozen_string_literal: true

require 'json'

module BSV
  module MCP
    # Finds a repeated key anywhere in a JSON request.
    #
    # +json+ before 3 lets the last copy of a repeated key win without a word,
    # so a request could carry two values of +network+ and run on the one a
    # reader of the first would not expect. The +allow_duplicate_key+ option is
    # honoured from +json+ 2.19.2, the gemspec's floor.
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

    # The stdio transport parses a frame for itself and only hands it to
    # {StrictServer#handle_json} when that parse fails, so it needs the same
    # check. Returning nil is how +mcp+'s own parse_line, which is private,
    # sends a frame down that second route.
    class StrictStdioTransport < ::MCP::Server::Transports::StdioTransport
      private

      def parse_line(line)
        RepeatedKeys.in?(line) ? nil : super
      end
    end
  end
end
