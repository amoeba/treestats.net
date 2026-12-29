module Sinatra
  module TreeStats
    module Routing
      module Admin
        def self.registered(app)
          app.get '/admin/login/?' do
            halt 404 if admin?

            headers['Cache-Control'] = 'no-store, private'
            @csrf_token = csrf_token
            session[:login_form_rendered_at] = Time.now.to_f

            haml :admin_login, layout: false
          end

          app.post '/admin/login/?' do
            verify_csrf!

            if admin_login_rate_limited?
              halt 404
            end

            if params['website'].to_s != ''
              record_failed_login_attempt!
              halt 404
            end

            rendered_at = session[:login_form_rendered_at].to_f
            if rendered_at <= 0 || (Time.now.to_f - rendered_at) < AdminHelper::LOGIN_MIN_FILL_SECONDS
              record_failed_login_attempt!
              halt 404
            end

            name = params['name'].to_s
            password = params['password'].to_s

            if name.empty? || password.empty?
              record_failed_login_attempt!
              halt 404
            end

            user = AdminUser.where(name: name).first

            if user && user.authenticate(password)
              session.clear
              session[:admin_user_id] = user.id.to_s
              session[:csrf] = SecureRandom.hex(32)
              redirect '/'
            else
              record_failed_login_attempt!
              halt 404
            end
          end

          app.post '/admin/logout/?' do
            verify_csrf!
            session.clear
            redirect '/'
          end

          app.post '/admin/character/:server/:name/archive/?' do |server, name|
            require_admin!
            verify_csrf!

            character = Character.unscoped.where(server: server, name: name).first
            halt 404 unless character

            target = params['archived'] == 'true'
            character.set(archived: target)

            content_type :html
            haml :_admin_widget, layout: false, locals: { character: character.reload }
          end

          app.get '/admin/?' do
            require_admin!

            haml :admin, layout: false
          end

          app.get '/admin/servers/?' do
            require_admin!

            render_admin_servers
          end

          app.get '/admin/token/?' do
            require_admin!

            @issued = session.delete(:issued_token)
            redirect '/admin/servers' unless @issued

            haml :admin_token, layout: false
          end

          app.post '/admin/upload-tokens/?' do
            require_admin!
            verify_csrf!

            generate_upload_token
          end

          app.post '/admin/upload-tokens/:id/revoke/?' do |id|
            require_admin!
            verify_csrf!

            token = ServerAuthToken.where(id: id).first
            halt 404 unless token
            token.destroy
            redirect '/admin/servers'
          end

          app.get '/admin/email/?' do
            require_admin!

            @from_address = MailHelper.from_address
            @configured = MailHelper.configured?
            @to = ''
            @subject = AdminHelper::TEST_EMAIL_SUBJECT
            @body = AdminHelper::TEST_EMAIL_BODY
            haml :admin_email, layout: false
          end

          app.post '/admin/email/?' do
            require_admin!
            verify_csrf!

            @from_address = MailHelper.from_address
            @configured = MailHelper.configured?
            @to = params['to'].to_s.strip
            @subject = params['subject'].to_s.strip
            @body = params['body'].to_s
            @subject = AdminHelper::TEST_EMAIL_SUBJECT if @subject.empty?
            @body = AdminHelper::TEST_EMAIL_BODY if @body.strip.empty?

            if valid_email_address?(@to)
              begin
                @message_id = MailHelper.deliver(to: @to, subject: @subject, body: @body)
                @sent_to = @to
              rescue MailHelper::Error => error
                @error = error.message
                status 502
              end
            else
              @error = 'Enter a valid email address.'
              status 422
            end

            haml :admin_email, layout: false
          end

          # Catch anything else under /admin before the /:server catch-all
          app.get '/admin/*' do
            halt 404
          end
        end
      end
    end
  end
end
