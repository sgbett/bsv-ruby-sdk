# frozen_string_literal: true

# Sets environment variables for the duration of a block and puts them back
# afterwards. A value of nil removes the variable.
module WithEnv
  module_function

  def with_env(vars)
    old = vars.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    vars.each { |k, v| v.nil? ? ENV.delete(k) : ENV.store(k, v) }
    yield
  ensure
    old.each { |k, v| v.nil? ? ENV.delete(k) : ENV.store(k, v) }
  end
end

RSpec.configure do |config|
  config.include WithEnv
end
