# Tests of reading the datetime-local value as UTC.
defmodule OpenPollStreamsWeb.Admin.LocalDatetimeTest do
  use ExUnit.Case, async: true

  alias OpenPollStreamsWeb.Admin.LocalDatetime

  describe "to_utc/1" do
    test "reads a datetime-local value without seconds as UTC" do
      assert LocalDatetime.to_utc("2026-12-01T09:30") == {:ok, ~U[2026-12-01 09:30:00Z]}
    end

    test "reads a value with seconds as UTC" do
      assert LocalDatetime.to_utc("2026-12-01T09:30:15") == {:ok, ~U[2026-12-01 09:30:15Z]}
    end

    test "blank or missing means no close time" do
      assert LocalDatetime.to_utc("") == {:ok, nil}
      assert LocalDatetime.to_utc("   ") == {:ok, nil}
      assert LocalDatetime.to_utc(nil) == {:ok, nil}
    end

    test "garbage is an error" do
      assert LocalDatetime.to_utc("tomorrow") == :error
      assert LocalDatetime.to_utc("2026-13-45T10:00") == :error
      assert LocalDatetime.to_utc("2026-12-01") == :error
      assert LocalDatetime.to_utc("2026-12-01 09:30") == :error
      assert LocalDatetime.to_utc("2026-12-01T09:30Z") == :error
      assert LocalDatetime.to_utc("2026-12-01T09:30+02:00") == :error
      assert LocalDatetime.to_utc(%{"a" => 1}) == :error
    end
  end
end
