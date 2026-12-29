require 'json'
require 'net/http'
require 'openssl'
require 'uri'

# Sends transactional email through Resend (https://resend.com).
module MailHelper
  API_URL = URI('https://api.resend.com/emails')
  DEFAULT_FROM = 'TreeStats <no-reply@treestats.net>'

  class Error < StandardError; end
  class ConfigurationError < Error; end
  class DeliveryError < Error; end

  # The sender configured for outbound mail. MAIL_FROM may be a bare address
  # or "Display Name <address>".
  def self.from_address
    from = ENV['MAIL_FROM'].to_s.strip
    from.empty? ? DEFAULT_FROM : from
  end

  def self.configured?
    !ENV['RESEND_API_KEY'].to_s.strip.empty?
  end

  # Sends a plain-text message and returns the Resend message id.
  # Raises ConfigurationError when the API key is missing, or DeliveryError
  # when Resend cannot be reached or rejects the message.
  def self.deliver(to:, subject:, body:, reply_to: nil)
    api_key = ENV['RESEND_API_KEY'].to_s.strip
    raise ConfigurationError, 'RESEND_API_KEY is not set' if api_key.empty?

    payload = {
      from: from_address,
      to: Array(to),
      subject: subject.to_s,
      text: body.to_s
    }
    reply_to = reply_to.to_s.strip
    payload[:reply_to] = reply_to unless reply_to.empty?

    request = Net::HTTP::Post.new(API_URL)
    request['Authorization'] = "Bearer #{api_key}"
    request['Content-Type'] = 'application/json'
    request.body = JSON.generate(payload)

    response = Net::HTTP.start(API_URL.hostname, API_URL.port, use_ssl: true, open_timeout: 10, read_timeout: 15) do |http|
      http.request(request)
    end

    parsed = parse_response(response)
    unless response.is_a?(Net::HTTPSuccess)
      detail = parsed['message'] || response.code
      raise DeliveryError, "Resend rejected the message (HTTP #{response.code}): #{detail}"
    end

    parsed['id']
  rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError => error
    raise DeliveryError, "Could not reach Resend: #{error.message}"
  end

  def self.parse_response(response)
    body = response.body.to_s
    return {} if body.empty?

    parsed = JSON.parse(body)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end
  private_class_method :parse_response
end
