with src as (
    select * from {{ source('raw', 'flights') }}
    where _overflow_1 is null                                   -- malformed rows (FL88888) are rejects
),
typed as (
    select
        flight_id,
        upper(trim(airline_code))                                as airline_code,
        airline_name,
        flight_number,
        origin_airport,
        destination_airport,
        {{ parse_provider_date('scheduled_departure_date') }}   as scheduled_departure_date,
        {{ is_ambiguous_date('scheduled_departure_date') }}     as departure_date_ambiguous,
        try_to_time(scheduled_departure_time, 'HH24:MI')        as scheduled_departure_time,
        try_to_time(scheduled_arrival_time, 'HH24:MI')          as scheduled_arrival_time,
        try_to_time(actual_departure_time, 'HH24:MI')           as actual_departure_time,
        try_to_time(actual_arrival_time, 'HH24:MI')             as actual_arrival_time,
        status,
        aircraft_type,
        try_to_number(passenger_count)                          as passenger_count,
        try_to_number(delay_minutes)                            as delay_minutes,
        coalesce(lower(delay_minutes) = 'late', try_to_number(delay_minutes) > 0, false) as is_delayed,
        try_to_decimal(distance_km, 10, 2)                      as distance_km,
        gate,
        terminal,
        try_to_timestamp_ntz(last_updated, 'YYYY-MM-DD HH24:MI:SS') as last_updated,
        (passenger_count is not null and try_to_number(passenger_count) is null)
          or (delay_minutes is not null and try_to_number(delay_minutes) is null and lower(delay_minutes) <> 'late')
                                                                 as has_unparsed_values,
        _source_file,
        _source_row_number,
        _loaded_at
    from src
)
select *
from typed
qualify row_number() over (
    partition by flight_id
    order by last_updated desc nulls last, _source_row_number desc   -- latest version wins; file order breaks ties
) = 1