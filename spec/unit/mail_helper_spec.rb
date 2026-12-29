require_relative '../spec_helper'

describe "MailHelperSpec" do
  def http_response(klass, code, message, body)
    response = klass.new('1.1', code, message)
    response.instance_variable_set(:@body, body)
    response.instance_variable_set(:@read, true)
    response
  end

  def with_fake_resend(response = nil, error: nil, requests: [])
    fake_http = Object.new
    fake_http.define_singleton_method(:request) do |request|
      requests << request
      raise error if error
      response
    end

    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) do |_host, _port, **_options, &block|
      block.call(fake_http)
    end

    yield requests
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  it "sends plain-text mail through Resend with the default sender" do
    response = http_response(Net::HTTPOK, '200', 'OK', JSON.generate(id: 're_123'))
    requests = []

    with_env('RESEND_API_KEY' => 're_test_key', 'MAIL_FROM' => nil) do
      with_fake_resend(response, requests: requests) do
        id = MailHelper.deliver(to: 'bryce@example.com', subject: 'Reset your password', body: 'Click here')
        assert_equal 're_123', id
      end
    end

    assert_equal 1, requests.length
    request = requests.first
    assert_equal 'POST', request.method
    assert_equal '/emails', request.path
    assert_equal 'Bearer re_test_key', request['Authorization']
    assert_equal 'application/json', request['Content-Type']
    assert_equal({
      'from' => 'TreeStats <no-reply@treestats.net>',
      'to' => ['bryce@example.com'],
      'subject' => 'Reset your password',
      'text' => 'Click here'
    }, JSON.parse(request.body))
  end

  it "honors MAIL_FROM and an optional reply-to address" do
    response = http_response(Net::HTTPOK, '200', 'OK', JSON.generate(id: 're_456'))
    requests = []

    with_env('RESEND_API_KEY' => 're_test_key', 'MAIL_FROM' => 'TreeStats <support@treestats.net>') do
      with_fake_resend(response, requests: requests) do
        MailHelper.deliver(to: 'player@example.com', subject: 'Hello', body: 'World', reply_to: 'alerts@treestats.net')
      end
    end

    payload = JSON.parse(requests.first.body)
    assert_equal 'TreeStats <support@treestats.net>', payload['from']
    assert_equal 'alerts@treestats.net', payload['reply_to']
  end

  it "ignores a blank MAIL_FROM" do
    with_env('MAIL_FROM' => '   ') do
      assert_equal 'TreeStats <no-reply@treestats.net>', MailHelper.from_address
    end
  end

  it "raises a ConfigurationError when RESEND_API_KEY is missing" do
    without_env('RESEND_API_KEY') do
      error = assert_raises(MailHelper::ConfigurationError) do
        MailHelper.deliver(to: 'bryce@example.com', subject: 'Hello', body: 'World')
      end
      assert_includes error.message, 'RESEND_API_KEY'
    end
  end

  it "raises a DeliveryError with Resend's message when delivery is rejected" do
    response = http_response(Net::HTTPUnauthorized, '401', 'Unauthorized', JSON.generate(message: 'API key is invalid'))

    with_env('RESEND_API_KEY' => 're_bad_key') do
      with_fake_resend(response) do
        error = assert_raises(MailHelper::DeliveryError) do
          MailHelper.deliver(to: 'bryce@example.com', subject: 'Hello', body: 'World')
        end
        assert_includes error.message, 'HTTP 401'
        assert_includes error.message, 'API key is invalid'
      end
    end
  end

  it "raises a DeliveryError when Resend cannot be reached" do
    with_env('RESEND_API_KEY' => 're_test_key') do
      with_fake_resend(error: SocketError.new('getaddrinfo failed')) do
        error = assert_raises(MailHelper::DeliveryError) do
          MailHelper.deliver(to: 'bryce@example.com', subject: 'Hello', body: 'World')
        end
        assert_includes error.message, 'Could not reach Resend'
        assert_includes error.message, 'getaddrinfo failed'
      end
    end
  end
end
