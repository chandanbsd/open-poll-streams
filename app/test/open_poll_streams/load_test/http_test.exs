# Tests of the load test's HTTP client.
defmodule OpenPollStreams.LoadTest.HttpTest do
  use ExUnit.Case, async: true

  alias OpenPollStreams.LoadTest.Http

  describe "connect/2 and the guard" do
    test "refuses a hosted URL before it opens a socket, unless the caller says it is allowed" do
      assert Http.connect("https://example.com") == {:error, :hosted_refused}
      assert Http.connect("http://localhost.evil.com:4000") == {:error, :hosted_refused}
      assert Http.connect("http://evil.com@localhost:4000") == {:error, :hosted_refused}
      assert Http.connect("not a url") == {:error, :hosted_refused}
    end
  end

  describe "cookies" do
    test "keeps name=value from each set-cookie header, dropping the attributes" do
      jar =
        Http.put_cookies(%{}, [
          {"content-type", "text/html"},
          {"set-cookie", "_app_key=SESSION; path=/; HttpOnly; SameSite=Lax"},
          {"set-cookie", "answered=a.b.c; path=/; max-age=86400"}
        ])

      assert jar == %{"_app_key" => "SESSION", "answered" => "a.b.c"}
    end

    test "a later cookie of the same name replaces the earlier one" do
      jar = Http.put_cookies(%{"_app_key" => "OLD"}, [{"set-cookie", "_app_key=NEW; path=/"}])
      assert jar == %{"_app_key" => "NEW"}
    end

    test "a cookie with an empty value, or a header that is not a cookie, is ignored or removes it" do
      assert Http.put_cookies(%{"a" => "1"}, [{"set-cookie", "a=; Max-Age=0"}]) == %{}
      assert Http.put_cookies(%{"a" => "1"}, [{"set-cookie", "garbage"}]) == %{"a" => "1"}
      assert Http.put_cookies(%{}, []) == %{}
    end

    test "the cookie request header joins the jar, and is nil for an empty jar" do
      assert Http.cookie_header(%{}) == nil
      assert Http.cookie_header(%{"a" => "1"}) == "a=1"
      assert Http.cookie_header(%{"a" => "1", "b" => "2"}) in ["a=1; b=2", "b=2; a=1"]
    end
  end

  describe "form_body/1" do
    test "url-encodes the pairs" do
      body = Http.form_body([{"_csrf_token", "a+b/c=="}, {"option_id", "12"}])
      assert body == "_csrf_token=a%2Bb%2Fc%3D%3D&option_id=12"
    end
  end
end
