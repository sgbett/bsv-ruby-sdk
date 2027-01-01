# frozen_string_literal: true

module BSV
  module MCP
    # Builds the MCP server for the BSV SDK and starts it over stdio.
    #
    # Logging goes to $stderr only; $stdout is the MCP protocol channel.
    module Server
      # Builds the MCP::Server instance with the given config. The tools
      # receive the config as their +server_context+.
      #
      # @param config [BSV::MCP::Config] network and ARC configuration
      # @return [StrictServer]
      def self.build(config = nil)
        config ||= Config.new

        StrictServer.new(
          name: 'bsv-sdk',
          version: BSV::VERSION,
          instructions: server_instructions(config),
          tools: registered_tools,
          server_context: config
        )
      end

      # Returns the list of tool classes registered with this server.
      #
      # @return [Array<Class>] tool classes inheriting from MCP::Tool
      def self.registered_tools
        [
          Tools::GenerateKey,
          Tools::DecodeTx,
          Tools::FetchUtxos,
          Tools::FetchTx,
          Tools::CheckBalance,
          Tools::BroadcastP2pkh
        ]
      end

      # Starts the MCP server over stdio using the standard StdioTransport.
      # Blocks until the client disconnects or the process is interrupted.
      #
      # @param config [BSV::MCP::Config] network and ARC configuration
      def self.start(config = nil)
        config ||= Config.new

        warn "BSV MCP server starting (network: #{config.network}, version: #{BSV::VERSION})"
        warn 'BSV_ARC_API_KEY is set but BSV_ARC_URL is not, so the key is not used' if config.arc_api_key && !config.arc_url

        server = build(config)
        transport = StrictStdioTransport.new(server)
        transport.open
      end

      # @api private
      def self.server_instructions(config)
        <<~INSTRUCTIONS.strip
          BSV blockchain SDK tools. Network: #{config.network}.
          Tools act on the #{config.network} network unless a call's network argument says otherwise.
          Keys are passed as WIF strings and are never persisted by the server.
          broadcast_p2pkh spends real satoshis. When it reports an outcome of not_known,
          look the transaction up by its txid before retrying: a retry can pay twice.
          Not finding it does not prove that it was not sent.
        INSTRUCTIONS
      end
      private_class_method :server_instructions
    end
  end
end
