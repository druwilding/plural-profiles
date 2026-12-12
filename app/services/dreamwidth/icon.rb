module Dreamwidth
  # One of a user's icons. Each can have several keywords, and posting names
  # it by any one of them. At most one is the default, which entries posted
  # without naming an icon use.
  Icon = Data.define(:id, :keywords, :url, :comment, :default) do
    def self.from_api(hash)
      new(id: hash.fetch("picid"), keywords: Array(hash["keywords"]), url: hash["url"], comment: hash["comment"].to_s,
        default: hash["default"] ? true : false)
    end
  end
end
