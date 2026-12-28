# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

# Copies dashboards between grafana/*.json and Grafana. Each file is named after
# the dashboard's uid.
class GrafanaSync
  class Error < StandardError; end

  DIR = File.expand_path("../grafana", __dir__)

  def initialize(url:, token:, dir: DIR)
    @url = url.chomp("/")
    @token = token
    @dir = dir
  end

  def uids
    Dir[File.join(@dir, "*.json")].map { |path| File.basename(path, ".json") }.sort
  end

  # Grafana rejects the push if the dashboard was saved there after the version in
  # the file, so edits made in the browser are not lost. force: true overwrites them.
  def push(uid, force: false)
    dashboard = read(uid)
    message = "Pushed from the treestats.net repository"
    request(Net::HTTP::Post, "/api/dashboards/db", dashboard: dashboard, overwrite: force, message: message)
    pull(uid)
  end

  def pull(uid)
    write(uid, live(uid))
  end

  def in_sync?(uid)
    comparable(read(uid)) == comparable(live(uid))
  end

  private

  def live(uid)
    # The numeric id belongs to one Grafana installation.
    request(Net::HTTP::Get, "/api/dashboards/uid/#{uid}").fetch("dashboard").except("id")
  end

  def comparable(dashboard)
    dashboard.except("version")
  end

  def path(uid)
    File.join(@dir, "#{uid}.json")
  end

  def read(uid)
    JSON.parse(File.read(path(uid)))
  end

  def write(uid, dashboard)
    File.write(path(uid), "#{JSON.pretty_generate(dashboard)}\n")
  end

  def request(verb, endpoint, body = nil)
    uri = URI("#{@url}#{endpoint}")
    req = verb.new(uri, "Authorization" => "Bearer #{@token}", "Content-Type" => "application/json")
    req.body = JSON.generate(body) if body
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 30) { |http| http.request(req) }
    return JSON.parse(res.body) if res.is_a?(Net::HTTPSuccess)

    if res.code == "412"
      raise Error, "The dashboard was changed in Grafana since the last sync. Run grafana:pull to keep those changes, or set FORCE=1 to overwrite them."
    end
    raise Error, "Grafana returned #{res.code} for #{endpoint}: #{res.body.to_s[0, 300]}"
  end
end
