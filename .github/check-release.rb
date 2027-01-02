# A newer tag can stop work until the signed build reaches the publisher.
require "yaml"

workflow = YAML.load_file(File.join(__dir__, "workflows/release.yml"))
abort "Workflow cancellation could stop both publishers" if workflow.key?("concurrency")
jobs = workflow.fetch("jobs")
groups = []
%w[mac ios].each do |platform|
  build = jobs.fetch("build-#{platform}")
  publish = jobs.fetch("publish-#{platform}")
  abort "The publisher must wait for its own build" unless publish["needs"] == "build-#{platform}"
  abort "A failed or cancelled build must skip publication" if publish.key?("if")
  abort "A new tag must replace the active build" unless build.dig("concurrency", "cancel-in-progress") == '${{ github.run_attempt == 1 }}'
  abort "An active upload must finish" unless publish.dig("concurrency", "cancel-in-progress") == false
  actions = [build, publish].map do |job|
    groups << job.fetch("concurrency").fetch("group")
    job.fetch("steps").find { |step| step["uses"]&.include?("/actions/release-#{platform}@") } or abort "Missing #{platform} action"
  end
  abort "Use the same release tooling for both jobs" unless actions.first["uses"] == actions.last["uses"]
  abort "Only the publisher can publish" unless actions.map { |a| a.dig("with", "stage") } == %w[build publish]
  %w[apps-token directory].each do |input|
    abort "Mismatched #{input}" unless actions.first.dig("with", input) == actions.last.dig("with", input)
  end
end
abort "Builds and publishers must have separate groups per platform" unless groups.uniq == groups
abort "A Mac-only tag must leave iOS alone" unless jobs.dig("build-ios", "if").include?("!startsWith(github.ref_name, 'v-mac-')")
