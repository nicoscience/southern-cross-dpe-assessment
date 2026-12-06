with src as (
    select * from {{ source('raw', 'passengers') }}
    where _overflow_1 is null
),
typed as (
    select
        passenger_id,
        booking_reference,                       -- masked by tag at query time
        flight_id,
        full_name,
        {{ parse_provider_date('date_of_birth', 'DD/MM/YYYY') }} as date_of_birth,  -- slash DOBs are day-first (31 vs 0)
        passport_number,
        nationality,
        email,
        phone_number,
        frequent_flyer_number,
        seat_number,
        special_assistance_notes,
        emergency_contact_name,
        emergency_contact_phone,
        try_to_timestamp_ntz(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') as event_timestamp,
        extract_batch,
        _source_file,
        _source_row_number,
        _loaded_at
    from src
    qualify row_number() over (
        partition by passenger_id, flight_id
        order by try_to_timestamp_ntz(event_timestamp, 'YYYY-MM-DD HH24:MI:SS') desc nulls last, _source_row_number desc
    ) = 1
)
select
    p.*,
    f.flight_id is not null as flight_found      -- 7 orphans: flight not delivered yet
from typed p
left join {{ ref('stg_flights') }} f on p.flight_id = f.flight_id