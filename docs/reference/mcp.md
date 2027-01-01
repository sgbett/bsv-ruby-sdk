---
title: MCP Server
nav_order: 6
parent: Reference
---

# MCP Server

The SDK ships with a built-in MCP (Model Context Protocol) server that exposes core BSV operations as tools for AI assistants such as Claude Code.

## Setup

### Claude Code

Add the server to your project's `.mcp.json`:

```json
{
  "mcpServers": {
    "bsv-sdk": {
      "command": "bundle",
      "args": ["exec", "bsv-mcp"],
      "cwd": "/path/to/your/project"
    }
  }
}
```

The `bsv-mcp` executable is installed automatically when the gem is bundled.

### Claude Desktop

Add to `~/Library/Application Support/Claude/claude_desktop_config.json` (macOS) or the equivalent on your platform:

```json
{
  "mcpServers": {
    "bsv-sdk": {
      "command": "bundle",
      "args": ["exec", "bsv-mcp"],
      "cwd": "/path/to/your/project"
    }
  }
}
```

## Available Tools

| Tool | Description |
|------|-------------|
| `generate_key` | Generate a new random BSV keypair (WIF + public key hex + address) |
| `decode_tx` | Parse and inspect a raw transaction hex string |
| `fetch_utxos` | Fetch the spendable UTXOs for an address from WhatsOnChain; a coin it shows as spent in a pending transaction is left out |
| `fetch_tx` | Fetch a full transaction by txid from WhatsOnChain |
| `check_balance` | Check the balance of an address or WIF private key, counting only spendable coins (not ones WhatsOnChain shows as spent in a pending transaction) |
| `broadcast_p2pkh` | Build, sign, and broadcast a P2PKH payment |

## Configuration

The server reads three environment variables at startup. A setting it cannot use stops the server: it writes one line to stderr naming the variable (never its value), writes nothing to stdout and exits with code 1.

| Variable | Default | Description |
|----------|---------|-------------|
| `BSV_NETWORK` | `mainnet` | `mainnet`, `testnet`, `main` or `test`, in any case. Unset means mainnet; a blank or unknown value stops the server, since a blank may be a `testnet` that failed to fill in |
| `BSV_ARC_URL` | *(none)* | An ARC endpoint for broadcasting. An absolute `http` or `https` URL with a host; leave out the `/v1` path, which is added for you. Refused: a login, a query, a fragment, template braces, a port outside 1 to 65535, a trailing `/v1` (in any case, with or without trailing slashes). A blank value counts as unset |
| `BSV_ARC_API_KEY` | *(none)* | Bearer token for `BSV_ARC_URL`, sent only there. It needs an `https` URL. Printable ASCII without spaces, once surrounding whitespace is trimmed; anything else stops the server, which never shows the value. Set without `BSV_ARC_URL`, it is not used, and the server says so on stderr. A blank value counts as unset |

Surrounding whitespace is removed from all three. The key is hidden from the configuration's `inspect` and `pp`, and removed from any broadcaster text shown in an error.

### Testnet

Set `BSV_NETWORK=testnet` to make testnet the default for every tool:

```json
{
  "mcpServers": {
    "bsv-sdk": {
      "command": "bundle",
      "args": ["exec", "bsv-mcp"],
      "cwd": "/path/to/your/project",
      "env": {
        "BSV_NETWORK": "testnet"
      }
    }
  }
}
```

### The network of a call

The tools that touch a network (`generate_key`, `fetch_utxos`, `fetch_tx`, `check_balance`, `broadcast_p2pkh`) take an optional `network` argument, `mainnet` or `testnet`, which overrides `BSV_NETWORK` for that call. Funds can move, so a request that could run on a network its sender did not mean is refused before any tool runs:

- a `network` beside `arguments` rather than inside it (an invalid-params error);
- a key repeated anywhere in the request's JSON, answered as unreadable JSON, whole batch included;
- a `network` other than `mainnet` or `testnet`, or any argument a tool does not declare.

Addresses and WIF keys must be for the call's network, and P2SH addresses are refused. The tools check this before they contact anything, and the error never repeats the input.

### Where a broadcast goes

- With `BSV_ARC_URL` set, a call on `BSV_NETWORK` broadcasts to it through the SDK's ARC protocol, with `BSV_ARC_API_KEY` as the bearer token if there is one.
- Any other call, meaning no `BSV_ARC_URL` or a `network` argument for the other network, goes to the SDK's default broadcaster for that network, with no key. That is GorillaPool, which the SDK drives through `BSV::Network::Protocols::Arcade`, not through its ARC protocol.

The key is sent to `BSV_ARC_URL` and nowhere else.

## `broadcast_p2pkh`

`broadcast_p2pkh` spends real satoshis. It takes `wif`, `to_address`, `satoshis` and an optional `network`, and checks them all before it fetches anything. `satoshis` is a whole number from 1 to 2,100,000,000,000,000.

**Coins and fee.** It fetches the sender's coins from WhatsOnChain and skips any that WhatsOnChain already marks as spent in a pending transaction. It takes the rest largest first, until they cover the amount and the fee for the transaction as built (the SDK's default of 100 satoshis per kilobyte), or reports insufficient funds with nothing sent. Change goes back to the sender's address, unless it is below the dust limit of 546 satoshis, in which case it is left to the fee; change of exactly 546 is kept.

**On success** it returns `txid` (display-order hex), `tx_status` (the broadcaster's status, such as `SEEN_ON_NETWORK`) and `hex` (the raw transaction).

**After sending**, an error carries `txid` and `outcome` in its structured content, and a `not_known` one also carries `hex`. It says which of two it is:

| `outcome` | Means | Next step |
|-----------|-------|-----------|
| `rejected` | A `txStatus` of `REJECTED`, `INVALID` or `MALFORMED`, or an HTTP 4xx with no `txStatus`. Never HTTP 408, 409, 499 or a 5xx, nor a reply with an orphan marker or another transaction's ID | The broadcaster reported a refusal; correct the cause before retrying |
| `not_known` | It may have been broadcast: a timeout, a dropped connection, a 5xx, a 4xx that the rule for `rejected` does not allow, a reply naming another transaction, or a `txStatus` that is missing, unrecognised or can still change | Look the transaction up by `txid` (with `fetch_tx` or a block explorer) before retrying: a retry can pay twice. Not finding it does not prove that it was not sent. Broadcasting the returned `hex` again, by any route, is safe, because it is the same payment |

**The same `txid` twice is one payment, not two.** Two calls for the same amount and address build the same transaction while WhatsOnChain's list of coins hasn't changed, so both can succeed though only one payment is made. For the same reason, a `rejected` doesn't settle an earlier `not_known` with the same `txid`: the broadcaster may be refusing the second copy of a payment that went out.

An error the tool returns before anything is sent has no `txid`: invalid input, insufficient funds, or an internal error, such as a dropped connection while fetching the coins. No answer at all, such as a client timeout or a lost connection to the server, is not known: check the sender's address before paying again. Text from the broadcaster in an error is made valid UTF-8, stripped of control, invisible and direction-changing characters and of the key, and shortened.

## Example Workflows

### Inspect a transaction

Ask your AI assistant:

> Decode this transaction hex and explain what it does:
> `0100000001...`

The assistant will call `decode_tx` and receive a structured breakdown of inputs, outputs, script types, and amounts.

### Check a balance

> What is the balance of address `1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa`?

The assistant calls `check_balance`, which queries WhatsOnChain and returns the total balance and individual UTXOs, leaving out any coin already spent in a pending transaction.

### Generate a key

> Generate a new BSV key for testnet.

The assistant calls `generate_key` with `network: testnet`. The WIF is returned in the response — it is never stored by the server. Store it securely immediately.

### Send a payment (testnet)

> Send 1000 satoshis from WIF `cNbVuq...` to address `mtest...` on testnet.

The assistant calls `broadcast_p2pkh`, which fetches the sender's coins, builds and signs the transaction, and broadcasts it. The txid, its status and the raw hex are returned on success.

**Important:** `broadcast_p2pkh` spends real satoshis. Always confirm the network and amounts before authorising the call.

## Security Considerations

- WIF private keys are passed in tool arguments. They are used only within the call and are never persisted by the server, but they do appear in MCP request logs. Use testnet keys for experimentation.
- The server runs locally over stdio and listens on no port. Its tools do make outbound requests, to WhatsOnChain and to the broadcaster.
- `broadcast_p2pkh` performs real network operations. On mainnet this spends real funds; on testnet it uses testnet coins only.
