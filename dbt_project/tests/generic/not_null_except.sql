{#
    not_null that tolerates NULLs only for keys listed in an exceptions relation (a seed).
    A seed instead of `config: where`: dbt 1.12 does not render ref() inside a YAML test's
    `where` (error "'ref' is undefined"), and a raw table name there would drop lineage.
    Any NULL on a key outside the list still fails, so a new broken station is not hidden.
#}
{% test not_null_except(model, column_name, exceptions, exception_key) %}

select {{ exception_key }}, {{ column_name }}
from {{ model }}
where {{ column_name }} is null
    and {{ exception_key }} not in (
        select {{ exception_key }} from {{ exceptions }}
    )

{% endtest %}
