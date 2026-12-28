# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

# Copies dashboards between grafana/*.json and Grafana, and alert rule groups
# between grafana/alerts/*.json and Grafana. Dashboard files are named after the
# dashboard's uid. Alert files can have any name.
class GrafanaSync
  class Error < StandardError; end
  class NotFound < Error; end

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

  def alert_files
    Dir[File.join(@dir, "alerts", "*.json")].sort
  end

  # Rule groups have no version, so compare when the rules were last saved.
  def push_alerts(file, force: false)
    group = JSON.parse(File.read(file))
    current = live_alerts(group)
    if current && !force && last_saved(current) != last_saved(group)
      raise Error, changed_message("The alert rules were")
    end

    uid = group.fetch("folderUid")
    request(Net::HTTP::Post, "/api/folders", uid: uid, title: group.fetch("title")) unless folder?(uid)
    request(Net::HTTP::Put, alerts_path(group), group)
    pull_alerts(file)
  end

  def pull_alerts(file)
    group = JSON.parse(File.read(file))
    current = live_alerts(group) or raise Error, "Grafana has no alert group named #{group["title"]}."
    File.write(file, "#{JSON.pretty_generate(current)}\n")
  end

  def alerts_in_sync?(file)
    group = JSON.parse(File.read(file))
    group == live_alerts(group)
  end

  private

  def alerts_path(group)
    title = URI.encode_uri_component(group.fetch("title"))
    "/api/v1/provisioning/folder/#{group.fetch("folderUid")}/rule-groups/#{title}"
  end

  def live_alerts(group)
    return unless folder?(group.fetch("folderUid"))

    current = request(Net::HTTP::Get, alerts_path(group))
    # Numeric ids belong to one Grafana installation.
    current.merge("rules" => current.fetch("rules").map { |rule| rule.except("id", "orgID") })
  rescue NotFound
    nil
  end

  def last_saved(group)
    group.fetch("rules").to_h { |rule| [rule["uid"], rule["updated"]] }
  end

  # Asking for a missing folder, or its rules, gives editors a 403 rather than a 404.
  def folder?(uid)
    request(Net::HTTP::Get, "/api/folders").any? { |folder| folder["uid"] == uid }
  end

  def changed_message(subject)
    "#{subject} changed in Grafana since the last sync. Run grafana:pull to keep those changes, or set FORCE=1 to overwrite them."
  end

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
    # Keeps alert rules editable in the browser.
    req["X-Disable-Provenance"] = "true"
    req.body = JSON.generate(body) if body
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 10, read_timeout: 30) { |http| http.request(req) }
    return JSON.parse(res.body) if res.is_a?(Net::HTTPSuccess)

    raise Error, changed_message("The dashboard was") if res.code == "412"

    raise (res.code == "404" ? NotFound : Error), "Grafana returned #{res.code} for #{endpoint}: #{res.body.to_s[0, 300]}"
  end
end
