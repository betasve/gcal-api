# lib/tasks/google.rake
require "webrick"
require "googleauth"
require "googleauth/stores/file_token_store"

namespace :google do
  desc "Authorize Google Calendar (opens browser and saves token)"
  task :authorize => :environment do
    cfg = Rails.configuration.x.google_calendar

    client_id = Google::Auth::ClientId.new(cfg.client_id, cfg.client_secret)
    token_store = Google::Auth::Stores::FileTokenStore.new(file: cfg.token_path)
    authorizer = Google::Auth::UserAuthorizer.new(client_id, cfg.scope, token_store)

    # Start a local server to capture redirect (installed app flow)
    redirect_uri = "http://localhost:4567/oauth2callback"
    server = WEBrick::HTTPServer.new(Port: 4567, Logger: WEBrick::Log.new($stdout, WEBrick::Log::FATAL), AccessLog: [])

    code_queue = Queue.new
    server.mount_proc "/oauth2callback" do |req, res|
      if (code = req.query["code"])
        code_queue << code
        res.status = 200
        res.body = "Authorization complete. You can close this tab."
        Thread.new { server.shutdown }
      else
        res.status = 400
        res.body = "Missing code"
      end
    end

    Thread.new { server.start }

    user_id = cfg.user_id
    url = authorizer.get_authorization_url(base_url: redirect_uri)

    puts "\nOpen this URL in your browser:\n\n#{url}\n\n"
    puts "Waiting for OAuth callback on #{redirect_uri} ..."

    auth_code = code_queue.pop
    credentials = authorizer.get_and_store_credentials_from_code(
      user_id: user_id,
      code: auth_code,
      base_url: redirect_uri
    )

    if credentials&.refresh_token
      puts "\n✅ Authorized. Token saved to: #{cfg.token_path}"
    else
      puts "\n⚠️ Authorized, but no refresh_token saved. Ensure 'Desktop app' OAuth client type and full consent."
    end
  end
end
