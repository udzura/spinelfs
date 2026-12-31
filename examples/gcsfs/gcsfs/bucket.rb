require "json"
require "net/https"
require "uri"

module GCSFS
  class Bucket
    # Bound the in-memory inode tree. Never mount a truncated listing.
    MAX_OBJECTS = 10_000

    def initialize(name)
      raise ArgumentError, "invalid bucket" unless /\A[a-z0-9][a-z0-9._-]+[a-z0-9]\z/.match?(name)
      @name = name
      @path = "/storage/v1/b/#{name}/o"
    end

    def list_page(prefix, token)
      query = "#{@path}?prefix=#{URI.encode_uri_component(prefix)}&maxResults=500"
      query += "&fields=nextPageToken,items(name,size,generation)"
      query += "&pageToken=#{URI.encode_uri_component(token)}" if token
      get(query, nil, nil)
    end

    def each_object(prefix)
      count = 0
      token = nil
      loop do
        page = JSON.parse(list_page(prefix, token))
        (page["items"] || []).each do |item|
          count += 1
          raise "more than #{MAX_OBJECTS} objects, use a narrower prefix" if count > MAX_OBJECTS
          name = item.fetch("name")
          generation = item.fetch("generation")
          size = item.fetch("size")
          unless /\A[0-9]+\z/.match?(generation) && /\A[0-9]+\z/.match?(size)
            raise "invalid object metadata"
          end
          yield name, generation, size.to_i
        end
        token = page["nextPageToken"]
        break if token.nil? || token.empty?
      end
    end

    def read(name, generation, size, offset, count)
      path = "#{@path}/#{URI.encode_uri_component(name)}?alt=media&generation=#{generation}"
      span = "#{offset}-#{offset + count - 1}"
      data = get(path, "bytes=#{span}", "bytes #{span}/#{size}")
      raise Errno::EIO unless data.bytesize == count
      data
    end

    def get(path, range, expected)
      # Each request owns its connection. FUSE workers may read simultaneously.
      http = Net::HTTP.new("storage.googleapis.com", 443, nil)
      http.use_ssl = true
      http.open_timeout = 10
      http.read_timeout = 30
      http.write_timeout = 10
      http.max_retries = 0
      # Request stored bytes, including for gzip-encoded objects.
      req = Net::HTTP::Get.new(path, { "Accept-Encoding" => range ? "gzip" : "identity" })
      req["Range"] = range if range
      response = http.request(req) do |res|
        check_response(res.code, res["Content-Range"], expected)
      end
      response.body
    rescue Timeout::Error
      raise Errno::ETIMEDOUT
    end

    # Check headers before reading the body. A server ignoring Range could
    # otherwise send an entire multi-gigabyte object for a tiny read.
    def check_response(code, content_range, expected)
      case code
      when "401", "403" then raise Errno::EACCES, "GCS HTTP #{code}"
      when "404" then raise Errno::ENOENT, "GCS HTTP 404"
      when "429", "503" then raise Errno::EAGAIN, "GCS HTTP #{code}"
      end
      if expected
        raise Errno::EIO, "invalid GCS range response" unless code == "206" && content_range == expected
      else
        raise Errno::EIO, "GCS HTTP #{code}" unless code == "200"
      end
    end
  end
end
