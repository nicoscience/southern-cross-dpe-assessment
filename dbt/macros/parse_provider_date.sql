{% macro parse_provider_date(col, ambiguous_slash_format=none) %}
case
  when regexp_like({{ col }}, '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')   then try_to_date({{ col }}, 'YYYY-MM-DD')
  when regexp_like({{ col }}, '^[0-9]{8}$')                      then try_to_date({{ col }}, 'YYYYMMDD')
  when regexp_like({{ col }}, '^[0-9]{2}-[A-Za-z]{3}-[0-9]{4}$') then try_to_date({{ col }}, 'DD-MON-YYYY')
  when regexp_like({{ col }}, '^[0-9]{2}/[0-9]{2}/[0-9]{4}$') then
    case
      when try_to_number(split_part({{ col }}, '/', 1)) > 12 then try_to_date({{ col }}, 'DD/MM/YYYY')
      when try_to_number(split_part({{ col }}, '/', 2)) > 12 then try_to_date({{ col }}, 'MM/DD/YYYY')
      when split_part({{ col }}, '/', 1) = split_part({{ col }}, '/', 2) then try_to_date({{ col }}, 'DD/MM/YYYY')
      {% if ambiguous_slash_format %}
      else try_to_date({{ col }}, '{{ ambiguous_slash_format }}')
      {% else %}
      else null
      {% endif %}
    end
end
{% endmacro %}


{% macro is_ambiguous_date(col) %}
coalesce(
  regexp_like({{ col }}, '^[0-9]{2}/[0-9]{2}/[0-9]{4}$')
  and try_to_number(split_part({{ col }}, '/', 1)) <= 12
  and try_to_number(split_part({{ col }}, '/', 2)) <= 12
  and split_part({{ col }}, '/', 1) <> split_part({{ col }}, '/', 2),
  false
)
{% endmacro %}