# frozen_string_literal: true

require 'mcp'

module BSV
  module MCP
    autoload :Config, 'bsv/mcp/config'
    autoload :Server, 'bsv/mcp/server'
    autoload :RepeatedKeys, 'bsv/mcp/strict_server'
    autoload :StrictServer, 'bsv/mcp/strict_server'
    autoload :StdioParseLineHook, 'bsv/mcp/strict_server'
    autoload :StrictStdioTransport, 'bsv/mcp/strict_server'

    module Tools
      autoload :Helpers,         'bsv/mcp/tools/helpers'
      autoload :InputChecks,     'bsv/mcp/tools/input_checks'
      autoload :GenerateKey,     'bsv/mcp/tools/generate_key'
      autoload :DecodeTx,        'bsv/mcp/tools/decode_tx'
      autoload :FetchUtxos,      'bsv/mcp/tools/fetch_utxos'
      autoload :FetchTx,         'bsv/mcp/tools/fetch_tx'
      autoload :CheckBalance,    'bsv/mcp/tools/check_balance'
      autoload :BroadcastOutcome, 'bsv/mcp/tools/broadcast_outcome'
      autoload :BroadcastP2pkh, 'bsv/mcp/tools/broadcast_p2pkh'
    end
  end
end
