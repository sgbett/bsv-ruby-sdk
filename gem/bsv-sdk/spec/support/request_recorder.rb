# frozen_string_literal: true

require 'net/http'
require_relative 'fake_http_response'

# Stands in for the network at +Net::HTTP.start+, so the real provider and
# protocol code runs and a spec can see exactly what would have been sent.
#
# Every request is recorded, including one to a host the spec did not list;
# that one then raises, so a request nobody expected cannot go unnoticed.
#
# @example
#   recorder = record_requests([{ host: 'api.whatsonchain.com', body: '[]' }])
#   tool.call(address: address, server_context: config)
#   expect(recorder.requests.map(&:authorization)).to all(be_nil)
module RequestRecorder
  Request = Data.define(:host, :tls, :http_method, :path, :authorization, :body)

  class UnexpectedRequest < StandardError; end

  # One answer the spec gives. +path+ (a String or Regexp) narrows a route;
  # +body+ may be a callable that takes the request, for a reply that depends
  # on it; +raise_error+ is raised in place of a response.
  Route = Struct.new(:host, :path, :code, :body, :raise_error, keyword_init: true)

  Connection = Struct.new(:recorder, :host, :tls) do
    def request(http_request)
      recorder.answer(host, tls, http_request)
    end
  end

  class Recorder
    include FakeHttpResponse

    attr_reader :requests

    def initialize(routes)
      @routes = routes.map { |route| Route.new(code: 200, body: '', **route) }
      @requests = []
    end

    def connect(host, tls)
      return Connection.new(self, host, tls) if @routes.any? { |route| route.host == host }

      @requests << Request.new(host: host, tls: tls, http_method: nil, path: nil, authorization: nil, body: nil)
      raise UnexpectedRequest, "no route for host #{host}"
    end

    def answer(host, tls, http_request)
      @requests << Request.new(host: host, tls: tls, http_method: http_request.method, path: http_request.path,
                               authorization: http_request['Authorization'], body: http_request.body)
      route = @routes.find { |r| r.host == host && path_matches?(r.path, http_request.path) }
      raise UnexpectedRequest, "no route for #{host}#{http_request.path}" unless route
      raise route.raise_error if route.raise_error

      body = route.body.respond_to?(:call) ? route.body.call(http_request) : route.body
      fake_http_response(route.code, body)
    end

    private

    def path_matches?(wanted, actual)
      return true if wanted.nil?

      wanted.is_a?(Regexp) ? wanted.match?(actual) : wanted == actual
    end
  end

  def record_requests(routes)
    recorder = Recorder.new(routes)
    allow(Net::HTTP).to receive(:start) do |host, _port, use_ssl: false, &block|
      block.call(recorder.connect(host, use_ssl))
    end
    recorder
  end
end

RSpec.configure do |config|
  config.include RequestRecorder
end
