# frozen_string_literal: true

module BSV
  module MCP
    module Tools
      # Checks on what a client sends, made before anything is derived from it
      # or sent anywhere.
      #
      # Each check returns what it decoded, or raises {InvalidInput}. The
      # message is fixed text: input may be a private key, and no part of it
      # may reach an error response, in text or in +structuredContent+.
      module InputChecks
        # Raised for input that is not what the tool needs. The message names
        # the parameter and never repeats any of its value.
        class InvalidInput < StandardError; end

        # A WIF is at most 52 characters and an address at most 35.
        # +Base58.decode+ is quadratic, so longer input is refused undecoded.
        MAX_LENGTH = 64

        # 21 million coins, the most that can exist, and so the most one payment
        # can carry.
        MAX_SATOSHIS = 2_100_000_000_000_000

        BASE58_PATTERN = /\A[1-9A-HJ-NP-Za-km-z]+\z/
        ADDRESS_HASH_BYTES = 20
        ADDRESS_VERSIONS = {
          mainnet: BSV::Primitives::PublicKey::MAINNET_PUBKEY_HASH,
          testnet: BSV::Primitives::PublicKey::TESTNET_PUBKEY_HASH
        }.freeze
        WIF_VERSIONS = {
          mainnet: BSV::Primitives::PrivateKey::MAINNET_PREFIX,
          testnet: BSV::Primitives::PrivateKey::TESTNET_PREFIX
        }.freeze

        # @param value [Object] the P2PKH address a client sent
        # @param network [Symbol] :mainnet or :testnet
        # @param field [String] the parameter's name, for the message
        # @return [String] the address's 20-byte public key hash
        # @raise [InvalidInput] unless +value+ is a P2PKH address for +network+
        def self.address_hash(value, network, field:)
          hash = p2pkh_hash(decode(value), network)
          raise InvalidInput, "#{field} is not a valid #{network} P2PKH address" unless hash

          hash
        end

        # @param value [Object] the P2PKH address a client sent
        # @param network [Symbol] :mainnet or :testnet
        # @param field [String] the parameter's name, for the message
        # @return [String] +value+, once it is known to be an address for +network+
        # @raise [InvalidInput] unless it is one
        def self.address(value, network, field:)
          address_hash(value, network, field: field)
          value
        end

        # @param value [Object] the WIF a client sent
        # @param network [Symbol] :mainnet or :testnet
        # @param field [String] the parameter's name, for the message
        # @return [BSV::Primitives::PrivateKey]
        # @raise [InvalidInput] unless +value+ is a WIF private key for +network+
        def self.private_key(value, network, field:)
          key = wif_key(decode(value), value, network)
          raise InvalidInput, "#{field} is not a valid #{network} WIF private key" unless key

          key
        end

        # @param value [Object] a P2PKH address or WIF a client sent
        # @param network [Symbol] :mainnet or :testnet
        # @param field [String] the parameter's name, for the message
        # @return [String] the address, derived from the key when +value+ is a WIF
        # @raise [InvalidInput] unless +value+ is one or the other, for +network+
        def self.address_or_wif(value, network, field:)
          decoded = decode(value)
          return value if p2pkh_hash(decoded, network)

          key = wif_key(decoded, value, network)
          raise InvalidInput, "#{field} is not a valid #{network} P2PKH address or WIF private key" unless key

          key.public_key.address(network: network)
        end

        # JSON Schema counts 1000.0 as an integer, so a whole number of any
        # numeric type is taken, and returned as an Integer.
        #
        # @param value [Object] the amount a client sent
        # @param field [String] the parameter's name, for the message
        # @return [Integer]
        # @raise [InvalidInput] unless +value+ is a whole number of satoshis that can exist
        def self.satoshis(value, field:)
          whole = value.is_a?(Numeric) && (1..MAX_SATOSHIS).cover?(value) && value.to_i == value
          raise InvalidInput, "#{field} is not a whole number from 1 to #{MAX_SATOSHIS}" unless whole

          value.to_i
        end

        # @param value [Object] the transaction ID a client sent
        # @param field [String] the parameter's name, for the message
        # @return [String] +value+, as 64 characters of display-order hex
        # @raise [InvalidInput] unless +value+ is one
        def self.dtxid_hex(value, field:)
          BSV::Primitives::Hex.validate_dtxid_hex!(value)
        rescue ArgumentError
          raise InvalidInput, "#{field} is not a 64-character hex transaction ID"
        end

        # @param value [Object] the hex a client sent
        # @param field [String] the parameter's name, for the message
        # @return [String] +value+, once it is known to be an even number of hex digits
        # @raise [InvalidInput] unless it is
        def self.hex(value, field:)
          raise InvalidInput, "#{field} is not hex: it must be an even number of hex digits" unless BSV::Primitives::Hex.valid?(value)

          value
        end

        # The decoded version byte and payload, or nil for anything that is not
        # Base58Check text of a sensible length.
        # @api private
        def self.decode(value)
          return unless value.is_a?(String) && value.bytesize <= MAX_LENGTH && value.b.match?(BASE58_PATTERN)

          BSV::Primitives::Base58.check_decode(value, prefix_length: 1)
        rescue BSV::Primitives::Base58::ChecksumError, ArgumentError
          nil
        end
        private_class_method :decode

        # @api private
        def self.p2pkh_hash(decoded, network)
          return unless decoded && decoded[:prefix] == ADDRESS_VERSIONS.fetch(network)

          decoded[:data] if decoded[:data].bytesize == ADDRESS_HASH_BYTES
        end
        private_class_method :p2pkh_hash

        # +PrivateKey.from_wif+ discards the network prefix, so it is compared
        # here first.
        # @api private
        def self.wif_key(decoded, wif, network)
          return unless decoded && decoded[:prefix] == WIF_VERSIONS.fetch(network)

          BSV::Primitives::PrivateKey.from_wif(wif)
        rescue ArgumentError
          nil
        end
        private_class_method :wif_key
      end
    end
  end
end
