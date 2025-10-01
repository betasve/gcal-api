# app/services/google_calendar/events.rb
require "ice_cube"

module GoogleCalendar
  class Events
    attr_reader :service, :calendar_id

    def initialize(calendar_id: Rails.configuration.x.google_calendar.default_calendar_id)
      @service = GoogleCalendar::Client.build
      @calendar_id = calendar_id
      Rails.logger.debug("[GoogleCalendar::Events] Initialized with calendar_id=#{calendar_id.inspect}")
    end

    # List upcoming events
    def list(max_results: 10, time_min: Time.now.utc.iso8601)
      Rails.logger.debug("[GoogleCalendar::Events] list(max_results=#{max_results}, time_min=#{time_min})")
      events = service.list_events(
        calendar_id,
        max_results: max_results,
        order_by: "startTime",
        time_min: time_min
      )
      Rails.logger.debug("[GoogleCalendar::Events] list -> got #{events.items&.length || 0} items")
      events
    end

    # Create event
    #
    # Recurrence options (choose one style):
    #  A) schedule:  IceCube::Schedule
    #  B) rule:      IceCube::Rule (we'll wrap it into a schedule using start_time)
    #  C) rrule:     String (e.g., "RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=10")
    #  D) recurrence: Array of RFC5545 lines (e.g., ["RRULE:...", "EXDATE:...", "RDATE:..."])
    #  Optional: rdates: [Time/Date/DateTime], exdates: [Time/Date/DateTime]
    def create(summary:, start_time:, end_time:, timezone: "Europe/Sofia", description: nil, location: nil,
               schedule: nil, rule: nil, rrule: nil, recurrence: nil, rdates: [], exdates: [])
      # Build recurrence array (RFC5545 lines) if any recurrence-related arg present
      recurrence_lines = build_recurrence_lines(
        start_time: start_time,
        timezone: timezone,
        schedule: schedule,
        rule: rule,
        rrule: rrule,
        recurrence: recurrence,
        rdates: rdates,
        exdates: exdates
      )

      event = Google::Apis::CalendarV3::Event.new(
        summary: summary,
        description: description,
        location: location,
        start: Google::Apis::CalendarV3::EventDateTime.new(date_time: start_time.iso8601, time_zone: timezone),
        end:   Google::Apis::CalendarV3::EventDateTime.new(date_time: end_time.iso8601,   time_zone: timezone),
        recurrence: recurrence_lines.presence
      )

      Rails.logger.debug("[GoogleCalendar::Events] create -> building Event:\n#{event.inspect}")

      created = service.insert_event(calendar_id, event)
      Rails.logger.debug("[GoogleCalendar::Events] create -> created Event:\n#{created.inspect}")
      created
    end

    # Get event
    def get(event_id)
      Rails.logger.debug("[GoogleCalendar::Events] get(#{event_id})")
      event = service.get_event(calendar_id, event_id)
      Rails.logger.debug("[GoogleCalendar::Events] get -> Event:\n#{event.inspect}")
      event
    end

    # Update event (partial-field update + recurrence support)
    #
    # You can pass the same recurrence params as in #create. If you pass any of them,
    # we will replace the existing recurrence with the new one.
    def update(event_id, **attrs)
      Rails.logger.debug("[GoogleCalendar::Events] update(#{event_id}) with attrs=#{attrs.keys.inspect}")

      existing = service.get_event(calendar_id, event_id)
      Rails.logger.debug("[GoogleCalendar::Events] update -> existing Event:\n#{existing.inspect}")

      existing.summary     = attrs[:summary]     if attrs.key?(:summary)
      existing.description = attrs[:description] if attrs.key?(:description)
      existing.location    = attrs[:location]    if attrs.key?(:location)

      if attrs[:start_time]
        tz = attrs[:timezone] || existing.start&.time_zone || "Europe/Sofia"
        existing.start = Google::Apis::CalendarV3::EventDateTime.new(
          date_time: attrs[:start_time].iso8601, time_zone: tz
        )
      end

      if attrs[:end_time]
        tz = attrs[:timezone] || existing.end&.time_zone || "Europe/Sofia"
        existing.end = Google::Apis::CalendarV3::EventDateTime.new(
          date_time: attrs[:end_time].iso8601, time_zone: tz
        )
      end

      # ✅ Only rebuild recurrence if the caller actually passed recurrence inputs
      recurrence_keys = %i[schedule rule rrule recurrence rdates exdates]
      if (attrs.keys & recurrence_keys).any?
        start_for_schedule = attrs[:start_time] || Time.parse(existing.start.date_time.to_s)
        tz_for_schedule    = attrs[:timezone]   || existing.start&.time_zone || "Europe/Sofia"

        existing.recurrence = build_recurrence_lines(
          start_time: start_for_schedule,
          timezone: tz_for_schedule,
          schedule: attrs[:schedule],
          rule: attrs[:rule],
          rrule: attrs[:rrule],
          recurrence: attrs[:recurrence],
          rdates: attrs[:rdates] || [],
          exdates: attrs[:exdates] || []
        ).presence
      end

      updated = service.update_event(calendar_id, event_id, existing)
      Rails.logger.debug("[GoogleCalendar::Events] update -> updated Event:\n#{updated.inspect}")
      updated
    end

    # Delete event
    def delete(event_id)
      Rails.logger.debug("[GoogleCalendar::Events] delete(#{event_id})")
      service.delete_event(calendar_id, event_id)
      Rails.logger.debug("[GoogleCalendar::Events] delete -> done")
      true
    end

    # ---- Helpers ----------------------------------------------------------------

    # Convert an event's recurrence lines back into an IceCube::Schedule (best-effort).
    # Useful for inspecting a stored recurrence in the console.
    def schedule_from_event(event)
      return nil if event.recurrence.blank? || event.start&.date_time.blank?

      dtstart_utc = Time.parse(event.start.date_time.to_s).utc
      vcal = <<~VCAL
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        DTSTART:#{dtstart_utc.strftime("%Y%m%dT%H%M%SZ")}
        #{event.recurrence.join("\n")}
        END:VEVENT
        END:VCALENDAR
      VCAL

      IceCube::Schedule.from_ical(vcal)
    rescue => e
      Rails.logger.debug("[GoogleCalendar::Events] schedule_from_event error: #{e.class}: #{e.message}")
      nil
    end

    private

    # Build Google Calendar recurrence array from various inputs.
    # Returns an Array of RFC5545 lines (e.g., ["RRULE:...", "EXDATE:...", "RDATE:..."]) or [].
    def build_recurrence_lines(start_time:, timezone:, schedule:, rule:, rrule:, recurrence:, rdates:, exdates:)
      # 1) Direct pass-through of full recurrence array
      if recurrence.is_a?(Array) && recurrence.any?
        Rails.logger.debug("[GoogleCalendar::Events] build_recurrence_lines using provided recurrence array #{recurrence}")
        return normalize_recurrence_lines(recurrence)
      end

      # 2) Direct RRULE string
      if rrule.is_a?(String) && rrule.strip.start_with?("RRULE")
        Rails.logger.debug("[GoogleCalendar::Events] build_recurrence_lines using RRULE string")
        lines = [rrule.strip]
        lines.concat build_rdate_lines(rdates)
        lines.concat build_exdate_lines(exdates)
        return lines
      end

      # 3) IceCube::Schedule
      if schedule.is_a?(IceCube::Schedule)
        Rails.logger.debug("[GoogleCalendar::Events] build_recurrence_lines from IceCube::Schedule")
        return schedule_to_gcal_lines(schedule, rdates: rdates, exdates: exdates)
      end

      # 4) IceCube::Rule (wrap in schedule starting at start_time/timezone)
      if rule.is_a?(IceCube::Rule)
        Rails.logger.debug("[GoogleCalendar::Events] build_recurrence_lines from IceCube::Rule")
        sched = IceCube::Schedule.new(start_time.in_time_zone(timezone))
        sched.add_recurrence_rule(rule)
        return schedule_to_gcal_lines(sched, rdates: rdates, exdates: exdates)
      end

      # 5) Only exception dates / RDATEs
      if rdates.present? || exdates.present?
        Rails.logger.debug("[GoogleCalendar::Events] build_recurrence_lines from only RDATE/EXDATE")
        return build_rdate_lines(rdates) + build_exdate_lines(exdates)
      end

      # No recurrence
      []
    end

    def schedule_to_gcal_lines(schedule, rdates:, exdates:)
      # IceCube exports a VCALENDAR; extract the useful lines
      ical = schedule.to_ical # contains DTSTART + RRULE + (possibly EXRULE etc.)
      lines = ical.each_line.map(&:strip)
      rrule_lines = lines.select { |l| l.start_with?("RRULE:") }

      out = []
      out.concat(rrule_lines)
      out.concat(build_rdate_lines(rdates))
      out.concat(build_exdate_lines(exdates))

      Rails.logger.debug("[GoogleCalendar::Events] schedule_to_gcal_lines -> #{out.inspect}")
      out
    end

    def build_rdate_lines(rdates)
      return [] if rdates.blank?
      values = rdates.map { |t| to_utc_stamp(t) }.join(",")
      ["RDATE:#{values}"]
    end

    def build_exdate_lines(exdates)
      return [] if exdates.blank?
      values = exdates.map { |t| to_utc_stamp(t) }.join(",")
      ["EXDATE:#{values}"]
    end

    # Convert to UTC compact ical stamp: YYYYMMDDTHHMMSSZ
    def to_utc_stamp(t)
      t = case t
          when DateTime then Time.parse(t.to_s)
          when Date     then t.to_time
          else t
          end
      t.utc.strftime("%Y%m%dT%H%M%SZ")
    end

    def normalize_recurrence_lines(arr)
      arr.map(&:to_s).map(&:strip).reject(&:blank?)
    end
  end
end
