require "spinelfs/model"
require "spinelfs/session" if RUBY_ENGINE == "spinel"

module SpinelFS
  def self.mount(root, at:)
    raise NotImplementedError, "mount requires Spinel on Linux" unless RUBY_ENGINE == "spinel"
    Session.new(root).run(at)
  end
end
