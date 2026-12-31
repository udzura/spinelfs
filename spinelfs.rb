require "spinelfs/model"
require "spinelfs/session" if RUBY_ENGINE == "spinel"

module SpinelFS
  def self.mount(root, at:, read_only: true)
    raise NotImplementedError, "mount requires Spinel on Linux" unless RUBY_ENGINE == "spinel"
    Session.new(root, read_only).run(at)
  end
end
