# frozen_string_literal: true

# Unit tests for main.rb.
# Run with: ruby test/test_main.rb

require 'coverage'
Coverage.start(lines: true)

require 'rspec/autorun'
require 'open3'
require 'tmpdir'
require 'rbconfig'

MAIN_RB = File.expand_path('../main.rb', __dir__)
require MAIN_RB

# Prints one line per example, grouped by describe/context, plus a summary.
class ReadableFormatter
  RSpec::Core::Formatters.register self, :example_group_started, :example_group_finished,
                                   :example_passed, :example_failed, :example_pending,
                                   :dump_failures, :dump_summary

  def initialize(output)
    @output = output
    @depth = 0
  end

  def example_group_started(notification)
    @output.puts if @depth.zero?
    @output.puts "#{indent}#{notification.group.description}"
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1
  end

  def example_passed(notification)
    @output.puts "#{indent}[PASS] #{notification.example.description}"
  end

  def example_failed(notification)
    @output.puts "#{indent}[FAIL] #{notification.example.description}"
  end

  def example_pending(notification)
    @output.puts "#{indent}[SKIP] #{notification.example.description}"
  end

  def dump_failures(notification)
    return if notification.failed_examples.empty?

    @output.puts "\nFailures:"
    notification.failed_examples.each_with_index do |example, index|
      @output.puts "\n  #{index + 1}) #{example.full_description}"
      @output.puts "     #{example.exception.class}: #{example.exception.message}".gsub("\n", "\n     ")
      location = example.exception.backtrace&.find { |l| l.include?(__dir__) || l.include?(MAIN_RB) }
      @output.puts "     # #{location}" if location
    end
  end

  def dump_summary(summary)
    @output.puts "\n#{summary.example_count} examples, #{summary.failure_count} failures, " \
                 "#{summary.pending_count} pending (#{summary.formatted_duration})"
  end

  private

  def indent
    '  ' * @depth
  end
end

RSpec.configure do |config|
  config.formatter = ReadableFormatter
  config.color = false
end

# Replaces the backtick call inside run_command so no real command is executed.
# $CHILD_STATUS is set by running `true` or `false`, which are not part of any
# BrowserStack toolchain. Returns an array of every command seen.
def stub_backtick(output: '', success: true)
  commands = []
  allow(self).to receive(:`) do |command|
    commands << command
    system(success ? 'true' : 'false')
    output
  end
  commands
end

# Builds a fake Net::HTTP response of the given class with a JSON/XML body.
def fake_response(body, klass: Net::HTTPOK, code: '200', message: 'OK')
  response = klass.new('1.1', code, message)
  allow(response).to receive(:body).and_return(body)
  response
end

# Stubs Net::HTTP.start so no connection is opened. Each call consumes the next
# response from `responses`. Returns an array of [host, port, options, request].
def stub_http(*responses)
  calls = []
  queue = responses.dup
  allow(Net::HTTP).to receive(:start) do |host, port, **options, &block|
    http = Object.new
    response = queue.length > 1 ? queue.shift : queue.first
    http.define_singleton_method(:request) do |req|
      calls << [host, port, options, req]
      response
    end
    block.call(http)
  end
  calls
end

# Step inputs validated at startup, in the order main.rb reads them.
REQUIRED_INPUTS = %w[
  AC_APK_PATH AC_TEST_APK_PATH AC_BROWSERSTACK_USERNAME
  AC_BROWSERSTACK_ACCESS_KEY AC_BROWSERSTACK_TIMEOUT AC_BROWSERSTACK_PAYLOAD
].freeze

RSpec.describe 'main.rb' do
  let(:tmpdir) { Dir.mktmpdir }

  around do |example|
    saved_env = ENV.to_h
    example.run
  ensure
    ENV.replace(saved_env)
  end

  after { FileUtils.rm_rf(tmpdir) }

  describe '#env_has_key' do
    it 'returns the value when the variable is set' do
      ENV['AC_TEST_KEY'] = 'value'
      expect(env_has_key('AC_TEST_KEY')).to eq('value')
    end

    it 'aborts with the key name when the variable is missing' do
      ENV.delete('AC_TEST_KEY')
      expect do
        expect { env_has_key('AC_TEST_KEY') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end.to output("Missing AC_TEST_KEY.\n").to_stderr
    end

    it 'aborts with the key name when the variable is empty' do
      ENV['AC_TEST_KEY'] = ''
      expect do
        expect { env_has_key('AC_TEST_KEY') }.to raise_error(SystemExit)
      end.to output("Missing AC_TEST_KEY.\n").to_stderr
    end

    it 'raises ArgumentError with context for a nil key' do
      expect { env_has_key(nil) }
        .to raise_error(ArgumentError, /env_has_key: expected a non-empty key, got nil/)
    end

    it 'raises ArgumentError with context for an empty key' do
      expect { env_has_key('') }
        .to raise_error(ArgumentError, /env_has_key: expected a non-empty key, got ""/)
    end
  end

  describe '#run_command' do
    it 'passes the composed command to the shell, prints it and returns the output' do
      commands = stub_backtick(output: "done\n")
      result = nil
      expect { result = run_command('ls -la /some/dir') }
        .to output("@@[command] ls -la /some/dir\n").to_stdout
      expect(commands).to eq(['ls -la /some/dir'])
      expect(result).to eq("done\n")
    end

    it 'raises when the command fails' do
      stub_backtick(success: false)
      expect do
        expect { run_command('false-command') }.to raise_error(RuntimeError, 'Command failed')
      end.to output.to_stdout
    end

    it 'raises ArgumentError with context for a nil command' do
      commands = stub_backtick
      expect { run_command(nil) }
        .to raise_error(ArgumentError, /run_command: expected a non-empty command, got nil/)
      expect(commands).to be_empty
    end

    it 'raises ArgumentError with context for an empty command' do
      commands = stub_backtick
      expect { run_command('  ') }
        .to raise_error(ArgumentError, /run_command: expected a non-empty command, got "  "/)
      expect(commands).to be_empty
    end
  end

  describe '#upload' do
    let(:apk) do
      File.join(tmpdir, 'app.apk').tap { |path| File.write(path, 'apk-bytes') }
    end

    it 'posts the file as multipart form data with basic auth and returns the parsed body' do
      calls = stub_http(fake_response('{"app_url":"bs://app123"}'))
      result = upload(apk, APP_UPLOAD_ENDPOINT, 'user', 'key')

      expect(result).to eq(app_url: 'bs://app123')
      host, port, options, req = calls.first
      expect([host, port, options]).to eq(['api-cloud.browserstack.com', 443, { use_ssl: true }])
      expect(req).to be_a(Net::HTTP::Post)
      expect(req.path).to eq('/app-automate/espresso/v2/app')
      expect(req['authorization']).to eq("Basic #{['user:key'].pack('m0')}")
    end

    it 'uses the test suite endpoint when asked' do
      calls = stub_http(fake_response('{"test_suite_url":"bs://suite"}'))
      expect(upload(apk, TEST_SUITE_UPLOAD_ENDPOINT, 'user', 'key')).to eq(test_suite_url: 'bs://suite')
      expect(calls.first.last.path).to eq('/app-automate/espresso/v2/test-suite')
    end

    it 'raises when the response is not JSON' do
      stub_http(fake_response('<html>bad gateway</html>'))
      expect { upload(apk, APP_UPLOAD_ENDPOINT, 'user', 'key') }.to raise_error(JSON::ParserError)
    end

    it 'raises ArgumentError with context for a nil file' do
      expect(Net::HTTP).not_to receive(:start)
      expect { upload(nil, APP_UPLOAD_ENDPOINT, 'user', 'key') }
        .to raise_error(ArgumentError, /upload: expected a non-empty file path, got nil/)
    end

    it 'raises ArgumentError with context for an empty file' do
      expect(Net::HTTP).not_to receive(:start)
      expect { upload('', APP_UPLOAD_ENDPOINT, 'user', 'key') }
        .to raise_error(ArgumentError, /upload: expected a non-empty file path, got ""/)
    end

    it 'raises ArgumentError with context when the file does not exist' do
      missing = File.join(tmpdir, 'missing.apk')
      expect(Net::HTTP).not_to receive(:start)
      expect { upload(missing, APP_UPLOAD_ENDPOINT, 'user', 'key') }
        .to raise_error(ArgumentError, /upload: file not found: #{Regexp.escape(missing)}/)
    end
  end

  describe '#post' do
    it 'sends the JSON payload with basic auth and returns the parsed body' do
      calls = stub_http(fake_response('{"message":"Success","build_id":"b1"}'))
      result = post('{"a":1}', APP_AUTOMATE_BUILD_ENDPOINT, 'user', 'key')

      expect(result).to eq(message: 'Success', build_id: 'b1')
      _host, _port, _options, req = calls.first
      expect(req.path).to eq('/app-automate/espresso/v2/build')
      expect(req['content-type']).to eq('application/json')
      expect(req.body).to eq('{"a":1}')
      expect(req['authorization']).to eq("Basic #{['user:key'].pack('m0')}")
    end

    it 'raises when the response is not JSON' do
      stub_http(fake_response('oops'))
      expect { post('{}', APP_AUTOMATE_BUILD_ENDPOINT, 'user', 'key') }.to raise_error(JSON::ParserError)
    end

    it 'raises ArgumentError with context for a nil payload' do
      expect(Net::HTTP).not_to receive(:start)
      expect { post(nil, APP_AUTOMATE_BUILD_ENDPOINT, 'user', 'key') }
        .to raise_error(ArgumentError, /post: expected a non-empty payload, got nil/)
    end

    it 'raises ArgumentError with context for an empty payload' do
      expect(Net::HTTP).not_to receive(:start)
      expect { post('', APP_AUTOMATE_BUILD_ENDPOINT, 'user', 'key') }
        .to raise_error(ArgumentError, /post: expected a non-empty payload, got ""/)
    end
  end

  describe '#build' do
    let(:payload) { '{"app":"AC_BROWSERSTACK_APP_URL","testSuite":"AC_BROWSERSTACK_TEST_URL"}' }

    it 'substitutes the uploaded URLs into the payload and returns the build id' do
      sent = nil
      allow(self).to receive(:post) do |body, endpoint, *|
        sent = [body, endpoint]
        { message: 'Success', build_id: 'b42' }
      end
      result = nil
      expect { result = build(payload, 'bs://app', 'bs://suite', 'user', 'key') }
        .to output("Build started successfully\n").to_stdout
      expect(result).to eq('b42')
      expect(sent).to eq(['{"app":"bs://app","testSuite":"bs://suite"}', APP_AUTOMATE_BUILD_ENDPOINT])
    end

    it 'exits with status 1 when BrowserStack does not report success' do
      allow(self).to receive(:post).and_return(message: 'Unauthorized')
      expect do
        expect { build(payload, 'bs://app', 'bs://suite', 'user', 'key') }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end.to output("Build failed\n").to_stdout
    end

    it 'raises ArgumentError with context for a nil payload' do
      expect { build(nil, 'bs://app', 'bs://suite', 'user', 'key') }
        .to raise_error(ArgumentError, /build: expected a non-empty payload, got nil/)
    end

    it 'raises ArgumentError with context for an empty payload' do
      expect { build('', 'bs://app', 'bs://suite', 'user', 'key') }
        .to raise_error(ArgumentError, /build: expected a non-empty payload, got ""/)
    end

    it 'raises ArgumentError with context when the app upload returned no URL' do
      expect { build(payload, nil, 'bs://suite', 'user', 'key') }
        .to raise_error(ArgumentError, /build: app upload returned no app_url, got nil/)
    end

    it 'raises ArgumentError with context when the test suite upload returned no URL' do
      expect { build(payload, 'bs://app', '', 'user', 'key') }
        .to raise_error(ArgumentError, /build: test suite upload returned no test_suite_url, got ""/)
    end
  end

  describe '#test_results' do
    let(:env_file) { File.join(tmpdir, 'env') }
    let(:devices) do
      [
        { device: 'Pixel 7-13.0', sessions: [{ id: 's1' }] },
        { device: 'Galaxy S22-12.0', sessions: [{ id: 's2' }] }
      ]
    end

    before do
      ENV['AC_OUTPUT_DIR'] = tmpdir
      ENV['AC_ENV_FILE_PATH'] = env_file
    end

    it 'downloads one JUnit report per device and exports AC_TEST_RESULT_PATH' do
      calls = stub_http(fake_response('<testsuite name="a"/>'), fake_response('<testsuite name="b"/>'))
      test_results('b1', devices, 'user', 'key')

      folder = File.join(tmpdir, 'test-results')
      expect(calls.map { |c| c.last.path }).to eq([
                                                    '/app-automate/espresso/v2/builds/b1/sessions/s1/report',
                                                    '/app-automate/espresso/v2/builds/b1/sessions/s2/report'
                                                  ])
      expect(File.read(File.join(folder, 'Pixel 7-13.0.xml'))).to eq('<testsuite name="a"/>')
      expect(File.read(File.join(folder, 'Galaxy S22-12.0.xml'))).to eq('<testsuite name="b"/>')
      expect(File.read(env_file)).to eq("AC_TEST_RESULT_PATH=#{folder}\n")
    end

    it 'reuses an existing report folder' do
      FileUtils.mkdir(File.join(tmpdir, 'test-results'))
      stub_http(fake_response('<x/>'))
      expect { test_results('b1', devices.first(1), 'user', 'key') }.not_to raise_error
    end

    it 'still exports AC_TEST_RESULT_PATH when there are no devices' do
      expect(Net::HTTP).not_to receive(:start)
      test_results('b1', [], 'user', 'key')
      expect(File.read(env_file)).to eq("AC_TEST_RESULT_PATH=#{tmpdir}/test-results\n")
    end

    it 'raises ArgumentError with context for nil devices' do
      expect { test_results('b1', nil, 'user', 'key') }
        .to raise_error(ArgumentError, /test_results: expected a list of devices, got nil/)
    end

    it 'raises with context when a device has no session' do
      expect { test_results('b1', [{ device: 'Pixel 7-13.0', sessions: [] }], 'user', 'key') }
        .to raise_error(RuntimeError, /test_results: no session id for device "Pixel 7-13.0" in build b1/)
    end
  end

  # AC_OUTPUT_DIR and AC_ENV_FILE_PATH are provided by the Appcircle runner and
  # only read once the build finishes, so they are validated in test_results.
  %w[AC_OUTPUT_DIR AC_ENV_FILE_PATH].each do |key|
    describe "#{key} validation" do
      before do
        ENV['AC_OUTPUT_DIR'] = tmpdir
        ENV['AC_ENV_FILE_PATH'] = File.join(tmpdir, 'env')
        expect(Net::HTTP).not_to receive(:start)
      end

      it "aborts when #{key} is missing" do
        ENV.delete(key)
        expect do
          expect { test_results('b1', [], 'user', 'key') }.to raise_error(SystemExit)
        end.to output("Missing #{key}.\n").to_stderr
      end

      it "aborts when #{key} is empty" do
        ENV[key] = ''
        expect do
          expect { test_results('b1', [], 'user', 'key') }.to raise_error(SystemExit)
        end.to output("Missing #{key}.\n").to_stderr
      end
    end
  end

  describe '#check_status' do
    before { allow(self).to receive(:sleep) }

    it 'finishes and fetches reports when the build passed' do
      devices = [{ device: 'Pixel', sessions: [{ id: 's1' }] }]
      calls = stub_http(fake_response(JSON.generate(status: 'passed', devices: devices)))
      expect(self).to receive(:test_results).with('b1', devices, 'user', 'key')

      expect { check_status('b1', 60, 'user', 'key') }.to output("Execution finished\n").to_stdout
      expect(calls.first.last.path).to eq('/app-automate/espresso/v2/builds/b1')
    end

    it 'skips reports when the response has no devices' do
      stub_http(fake_response('{"status":"done"}'))
      expect(self).not_to receive(:test_results)
      expect { check_status('b1', 60, 'user', 'key') }.to output("Execution finished\n").to_stdout
    end

    it 'polls every 10 seconds while the build is running' do
      calls = stub_http(fake_response('{"status":"running"}'), fake_response('{"status":"passed"}'))
      expect(self).to receive(:sleep).with(10).once
      expect { check_status('b1', 60, 'user', 'key') }
        .to output("Test plan is still running...\nExecution finished\n").to_stdout
      expect(calls.size).to eq(2)
    end

    it 'exits with status 1 when the build failed' do
      stub_http(fake_response('{"status":"failed"}'))
      expect do
        expect { check_status('b1', 60, 'user', 'key') }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      end.to output("Execution finished\nTest plan failed\n").to_stdout
    end

    it 'exits with status 1 when the timeout is used up' do
      stub_http(fake_response('{"status":"running"}'))
      expect do
        expect { check_status('b1', 10, 'user', 'key') }.to raise_error(SystemExit)
      end.to output("Test plan is still running...\nPlan timed out\n").to_stdout
    end

    it 'aborts with the HTTP status on a client or server error' do
      stub_http(fake_response('', klass: Net::HTTPUnauthorized, code: '401', message: 'Unauthorized'))
      expect do
        expect { check_status('b1', 60, 'user', 'key') }.to raise_error(SystemExit)
      end.to output(/Error checking status: 401 \(Unauthorized\)/).to_stderr
    end

    it 'raises ArgumentError with context for a nil build id' do
      expect { check_status(nil, 60, 'user', 'key') }
        .to raise_error(ArgumentError, /check_status: expected a non-empty build id, got nil/)
    end

    it 'raises ArgumentError with context for an empty build id' do
      expect { check_status('', 60, 'user', 'key') }
        .to raise_error(ArgumentError, /check_status: expected a non-empty build id, got ""/)
    end

    it 'raises ArgumentError with context for a nil timeout' do
      expect { check_status('b1', nil, 'user', 'key') }
        .to raise_error(ArgumentError, /check_status: expected a numeric timeout, got nil/)
    end
  end

  describe 'script entry point' do
    let(:base_env) do
      apk = File.join(tmpdir, 'app.apk')
      File.write(apk, '')
      ENV.to_h.keys.grep(/\AAC_/).to_h { |k| [k, nil] }.merge(
        'AC_APK_PATH' => apk,
        'AC_TEST_APK_PATH' => apk,
        'AC_BROWSERSTACK_USERNAME' => 'user',
        'AC_BROWSERSTACK_ACCESS_KEY' => 'key',
        'AC_BROWSERSTACK_TIMEOUT' => '600',
        'AC_BROWSERSTACK_PAYLOAD' => '{}'
      )
    end

    it 'does not run the step when main.rb is required' do
      # Reaching this example at all means `require MAIN_RB` above did not
      # abort with 'Missing AC_APK_PATH.' from the guarded top-level code.
      expect(defined?(check_status)).to eq('method')
    end

    # Each variable is cleared on its own, with every variable read before it
    # set, so the subprocess aborts during validation before any network call.
    REQUIRED_INPUTS.each_with_index do |key, index|
      { 'missing' => nil, 'empty' => '' }.each do |state, value|
        it "exits non-zero when #{key} is #{state}" do
          env = base_env.merge(REQUIRED_INPUTS[index..].to_h { |k| [k, value] })
          _stdout, stderr, status = Open3.capture3(env, "#{RbConfig.ruby} #{MAIN_RB}")
          expect(status.success?).to be(false)
          expect(stderr).to include("Missing #{key}.")
        end
      end
    end
  end
end

# Print the coverage report after all examples have run.
RSpec.configure do |config|
  config.after(:suite) do
    lines = Coverage.result.fetch(MAIN_RB, {})[:lines] || []
    relevant = lines.compact
    covered = relevant.count(&:positive?)
    percent = relevant.empty? ? 0.0 : (covered * 100.0 / relevant.size)
    puts "\nCoverage report"
    puts format('  main.rb: %<covered>d / %<total>d lines (%<percent>.1f%%)',
                covered: covered, total: relevant.size, percent: percent)
    puts '  (top-level script body is exercised via subprocess and is not counted here)'
  end
end
