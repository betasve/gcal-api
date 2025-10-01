# app/services/google_calendar/client.rb
module GoogleCalendar
  class Client
    def self.build
      cfg = Rails.configuration.x.google_calendar

      Rails.logger.debug("[GoogleCalendar::Client] Building client")

      client_id   = Google::Auth::ClientId.new(cfg.client_id, cfg.client_secret)
      token_store = Google::Auth::Stores::FileTokenStore.new(file: cfg.token_path)
      authorizer  = Google::Auth::UserAuthorizer.new(client_id, cfg.scope, token_store)

      user_id = cfg.user_id
      credentials = authorizer.get_credentials(user_id)

      if credentials.nil?
        raise "No stored credentials. Run: bin/rails google:authorize"
      end

      service = Google::Apis::CalendarV3::CalendarService.new
      service.client_options.application_name = "gcal_api"
      service.authorization = credentials

      Rails.logger.debug("[GoogleCalendar::Client] Client ready")
      service
    end
  end
end
