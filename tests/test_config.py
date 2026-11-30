"""Contract test between the Settings classes and .env.example: a fresh `git clone` +
`cp .env.example .env` must give every pipeline stage all the keys it requires,
otherwise the README Quick start breaks for anyone who isn't the author."""

from dotenv import dotenv_values

from config import PROJECT_ROOT, IngestSettings, LoadSettings, WarehouseSettings


def test_env_example_has_all_required_keys() -> None:
    # Compares key names only - deliberately not instantiating Settings, which would
    # also read variables exported in the shell and could mask a missing key.
    # Commented-out lines (e.g. the optional DATABRICKS_TOKEN) are not returned.
    env_example_keys = {
        key.lower() for key in dotenv_values(PROJECT_ROOT / ".env.example")
    }

    for settings_class in (IngestSettings, LoadSettings, WarehouseSettings):
        required_keys = {
            name
            for name, field in settings_class.model_fields.items()
            if field.is_required()
        }
        missing_keys = required_keys - env_example_keys
        assert not missing_keys, f"{settings_class.__name__} needs {missing_keys}"
