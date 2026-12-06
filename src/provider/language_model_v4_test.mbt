///|
test "V4 usage keeps cache and reasoning counters" {
  let usage = @provider.Usage::new(
    input_tokens=120,
    output_tokens=30,
    total_tokens=150,
    reasoning_tokens=8,
    cached_input_tokens=40,
    cache_write_input_tokens=12,
  )
  let v4 = @provider.LanguageModelV4Usage::from_usage(usage)
  assert_eq(v4.input_tokens.total, Some(120))
  assert_eq(v4.input_tokens.no_cache, Some(68))
  assert_eq(v4.input_tokens.cache_read, Some(40))
  assert_eq(v4.input_tokens.cache_write, Some(12))
  assert_eq(v4.output_tokens.total, Some(30))
  assert_eq(v4.output_tokens.text, Some(22))
  assert_eq(v4.output_tokens.reasoning, Some(8))
  assert_eq(v4.to_usage(), usage)
}

///|
test "V4 unknown usage does not fabricate zero counters" {
  let usage = @provider.LanguageModelV4Usage::unknown()
  assert_eq(usage.input_tokens.total, None)
  assert_eq(usage.input_tokens.no_cache, None)
  assert_eq(usage.input_tokens.cache_read, None)
  assert_eq(usage.input_tokens.cache_write, None)
  assert_eq(usage.output_tokens.total, None)
  assert_eq(usage.output_tokens.text, None)
  assert_eq(usage.output_tokens.reasoning, None)
  assert_eq(usage.raw, None)
}

///|
test "V4 stream conversion preserves lifecycle and diagnostics" {
  let start = @provider.LanguageModelV4StreamPart::from_stream_event(
    StreamStart,
  )
  assert_true(
    start is Some(V4StreamStart(warnings=values)) && values.length() == 0,
  )

  assert_true(
    @provider.LanguageModelV4StreamPart::from_stream_event(
      Warning(@provider.Warning::unsupported("topK")),
    )
    is None,
  )

  let delta = @provider.LanguageModelV4StreamPart::from_stream_event(
    TextDelta(id="text-0", delta="hello"),
  )
  assert_true(
    delta
    is Some(V4TextDelta(id="text-0", delta="hello", provider_metadata=metadata)) &&
    metadata.length() == 0,
  )

  let finish = @provider.LanguageModelV4StreamPart::from_stream_event(
    Finish(usage=@provider.Usage::zero(), reason=Stop),
  )
  assert_true(
    finish is Some(V4Finish(usage=value, reason~, provider_metadata=metadata)) &&
    reason.unified is V4FinishStop &&
    value.input_tokens.total == Some(0) &&
    metadata.length() == 0,
  )

  let error = @provider.LanguageModelV4StreamPart::from_stream_event(
    StreamError(
      @provider.StreamErrorInfo::new("broken", data={ "code": "bad" }),
    ),
  )
  match error {
    Some(V4Error(value)) => {
      assert_eq(value.message, "broken")
      assert_eq(value.data, Some(({ "code": "bad" } : Json)))
    }
    _ => fail("expected a structured V4 error")
  }
}

///|
test "V4 prompt is a distinct tagged shape with an explicit wire bridge" {
  let prompt = [
    @provider.LanguageModelMessage::system("You are concise"),
    @provider.LanguageModelMessage::user_parts([
      @provider.LanguageModelContentPart::text("hello"),
      @provider.LanguageModelContentPart::file_url(
        url="https://example.com/image.png",
        media_type="image/png",
      ),
    ]),
  ]
  let v4 = @provider.LanguageModelV4Prompt::from_language_model_prompt(prompt)
  assert_eq(v4.messages.length(), 2)
  assert_true(v4.messages[0] is V4SystemMessage(content="You are concise", ..))
  assert_true(
    v4.messages[1] is V4UserMessage(content=parts, ..) && parts.length() == 2,
  )

  let round_trip = v4.to_language_model_prompt()
  assert_eq(round_trip.length(), 2)
  assert_true(round_trip[0].role is System)
  assert_true(round_trip[1].role is User)
  assert_eq(round_trip[1].parts.length(), 2)
}

///|
test "V4 prompt bridge preserves text and normalizes wire tool content" {
  let prompt = [
    @provider.LanguageModelMessage::user("hello"),
    @provider.LanguageModelMessage::user_parts([
      @provider.LanguageModelContentPart::image_url(
        "https://example.com/image.png",
      ),
    ]),
    @provider.LanguageModelMessage::tool_parts("call-1", [
      @provider.LanguageModelContentPart::file_data(
        data="UERG",
        media_type="application/pdf",
        filename="report.pdf",
      ),
    ]),
  ]
  let round_trip = @provider.LanguageModelV4Prompt::from_language_model_prompt(
    prompt,
  ).to_language_model_prompt()
  assert_eq(round_trip[0], @provider.LanguageModelMessage::user("hello"))
  assert_true(
    round_trip[1].parts[0] is ImageUrl("https://example.com/image.png"),
  )
  assert_true(round_trip[2].role is Tool("call-1"))
  match round_trip[2].parts[0] {
    ToolResultPart(result) => {
      assert_eq(result.tool_call_id, "call-1")
      match result.output {
        LanguageModelToolContent(value~, ..) =>
          assert_true(
            value[0]
            is LanguageModelToolFileData(
              data="UERG",
              media_type="application/pdf",
              filename="report.pdf",
              ..
            ),
          )
        _ => fail("expected normalized multimodal tool output")
      }
    }
    _ => fail("expected a V4 tool-result part")
  }
}

///|
test "V4 prompt bridge keeps single text part provider options" {
  let prompt = [
    @provider.LanguageModelMessage::user_parts(
      [
        @provider.LanguageModelContentPart::text("cached").with_provider_options({
            "openai": { "promptCacheBreakpoint": { "mode": "explicit" } },
          },
        ),
      ],
      provider_options={ "message": { "keep": true } },
    ),
    @provider.LanguageModelMessage::assistant_parts([
      @provider.LanguageModelContentPart::text("answer").with_provider_options({
        "openaiCompatible": { "messageLevel": true },
      }),
    ]),
  ]
  let round_trip = @provider.LanguageModelV4Prompt::from_language_model_prompt(
    prompt,
  ).to_language_model_prompt()
  assert_true(round_trip[0].parts.length() == 1)
  assert_true(
    round_trip[0].parts[0].provider_options()
    is {
      "openai": { "promptCacheBreakpoint": { "mode": "explicit", .. }, .. },
      ..
    },
  )
  assert_true(round_trip[1].parts.length() == 1)
  assert_true(
    round_trip[1].parts[0].provider_options()
    is { "openaiCompatible": { "messageLevel": true, .. }, .. },
  )
}

///|
test "V4 call options merge provider values without mutating the source" {
  let original = @provider.LanguageModelV4CallOptions::new(
    @provider.LanguageModelV4Prompt::new([]),
    provider_options={ "provider": { "keep": true } },
  )
  let derived = original.with_provider_options({ "provider": { "added": 1 } })
  let changed = original.with_reasoning(V4ReasoningHigh)
  assert_true(
    original.provider_options is { "provider": { "keep": true, .. }, .. },
  )
  assert_true(
    derived.provider_options
    is { "provider": { "keep": true, "added": 1, .. }, .. },
  )
  assert_eq(original.reasoning, V4ReasoningProviderDefault)
  assert_eq(changed.reasoning, V4ReasoningHigh)
}

///|
test "V4 call option inputs are independent from legacy tool and format types" {
  let legacy_tools = [
    @provider.ToolDefinition::new(
      "lookup",
      { "type": "object", "properties": { "query": { "type": "string" } } },
      input_examples=[{ "query": "moon" }],
      strict=true,
    ),
    @provider.ToolDefinition::provider(
      id="anthropic.web_search",
      name="search",
      args={ "max_uses": 3 },
    ),
  ]
  let v4_tools = @provider.LanguageModelV4Tool::from_tool_definitions(
    legacy_tools,
  )
  match v4_tools[0] {
    V4FunctionTool(value) =>
      assert_eq(value.input_examples[0].input, { "query": "moon" })
    _ => fail("expected a V4 function tool")
  }
  match v4_tools[1] {
    V4ProviderTool(value) => {
      assert_eq(value.id, "anthropic.web_search")
      assert_eq(value.name, "search")
    }
    _ => fail("expected a V4 provider tool")
  }
  let round_trip_tools = @provider.LanguageModelV4Tool::to_tool_definitions(
    v4_tools,
  )
  match round_trip_tools[0] {
    FunctionTool(name~, input_examples~, strict~, ..) => {
      assert_eq(name, "lookup")
      assert_eq(input_examples, [{ "query": "moon" }])
      assert_eq(strict, Some(true))
    }
    _ => fail("expected a normalized function tool")
  }
  match round_trip_tools[1] {
    ProviderTool(id~, name~, args~) => {
      assert_eq(id, "anthropic.web_search")
      assert_eq(name, "search")
      assert_eq(args, { "max_uses": 3 })
    }
    _ => fail("expected a normalized provider tool")
  }

  let choice = @provider.LanguageModelV4ToolChoice::from_tool_choice(
    Named("lookup"),
  )
  assert_true(choice is V4ToolChoiceTool("lookup"))
  assert_eq(choice.to_tool_choice(), Named("lookup"))

  let format = @provider.LanguageModelV4ResponseFormat::json(
    schema={ "type": "object" },
    name="result",
    description="A result object",
  )
  assert_true(
    format
    is V4ResponseJson(
      {
        schema: Some({ "type": "object", .. }),
        name: Some("result"),
        description: Some("A result object"),
      },
    ),
  )
  assert_true(
    format.to_response_format()
    is JsonResponse({ schema: Some({ "type": "object", .. }), .. }),
  )
}
