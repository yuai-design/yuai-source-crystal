require "spec"
require "../src/yuai"

SRC = <<-YUAI
use generic.*
source Greeter {
  query greeting(name: String) : String
  command rename(next: String) : Result(String, String) invalidates [greeting]
}

component Main {
  fun render {
    <Column>
      {when Greeter.greeting(name: "World") {
        Ready(msg) => <Text>{msg}</Text>
      }}
      <Button onClick={Greeter.rename(next: "Yuai")}>"Rename"</Button>
    </Column>
  }
}
YUAI

describe "Yuai yuai-wire/v1" do
  it "creates a signed HandoffEnvelope and executes Source Bridge batches" do
    bundle = Yuai.compile(SRC)
    prefix = "Hello"

    greeter = Yuai::Source.new
      .query("greeting") { |args| JSON::Any.new("#{prefix} #{args["name"].as_s}") }
      .command("rename") do |args|
        next_name = args["next"].as_s
        prefix = "Hi #{next_name}"
        JSON::Any.new("renamed:#{next_name}")
      end

    host = Yuai::Host.new(bundle, {"Greeter" => greeter})
    secret = "crystal-secret"
    envelope = host.handoff(secret, "/assets/app.ybc", "/_yuai/bridge")

    envelope.version.should eq(1)
    envelope.bundle_url.should eq("/assets/app.ybc")
    envelope.bridge_url.should eq("/_yuai/bridge")
    envelope.mode.should eq("hydrate")

    signed = Base64.decode(envelope.snapshot)
    verified = Yuai.verify_snapshot(signed, secret)
    verified.size.should be > 0

    req_json = {
      requests: [
        {op: "subscribe", demand_id: "d1", source: "Greeter", query: "greeting", args: {name: "World"}},
        {op: "command", command_id: 7, source: "Greeter", command: "rename", args: {next: "Yuai"}},
        {op: "refresh", demand_id: "d1", source: "Greeter", query: "greeting", args: {name: "World"}},
        {op: "unsubscribe", demand_id: "d1"},
      ],
    }.to_json

    res = host.handle_bridge_batch(req_json)
    responses = res["responses"].as_a
    responses.size.should eq(3)
    responses[0]["type"].as_s.should eq("data_result")
    responses[0]["ok"].as_bool.should be_true
    responses[0]["value"].as_s.should eq("Hello World")
    responses[1]["type"].as_s.should eq("command_result")
    responses[1]["command_id"].as_i.should eq(7)
    responses[1]["value"].as_s.should eq("renamed:Yuai")
    responses[2]["value"].as_s.should eq("Hi Yuai World")
  end
end
