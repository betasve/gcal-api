# config/initializers/google_calendar.rb
require "googleauth"
require "googleauth/stores/file_token_store"
require "google/apis/calendar_v3"

Rails.application.configure do
  config.x.google_calendar = ActiveSupport::OrderedOptions.new

  creds = Rails.application.credentials.google || {}

  config.x.google_calendar.client_id     = creds[:client_id]
  config.x.google_calendar.client_secret = creds[:client_secret]
  config.x.google_calendar.scope         = [Google::Apis::CalendarV3::AUTH_CALENDAR]
  config.x.google_calendar.token_path    = Rails.root.join(creds[:token_path] || "oauth/user_token.yaml").to_s
  config.x.google_calendar.user_id       = "default_user" # logical key for token store

  # Optional: default calendar_id; "primary" is your personal calendar
  config.x.google_calendar.default_calendar_id = "primary"

  # Ensure token dir exists
  FileUtils.mkdir_p(File.dirname(config.x.google_calendar.token_path))
end
