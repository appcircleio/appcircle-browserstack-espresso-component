# Appcircle _BrowserStack App Automate - Espresso_ component

Run your Espresso tests on BrowserStack App Automate

## Required Inputs

- `AC_BROWSERSTACK_USERNAME`: BrowserStack username. Username of the BrowserStack account.
- `AC_BROWSERSTACK_ACCESS_KEY`: BrowserStack access key. Access key for the BrowserStack account.
- `AC_APK_PATH`: Path of the apk. Full path of the apk file
- `AC_TEST_APK_PATH`: Path of the test apk. Path for the generated *androidTest.apk file
- `AC_BROWSERSTACK_TIMEOUT`: Timeout. BrowserStack plan timeout in seconds

## Optional Inputs

- `AC_BROWSERSTACK_PAYLOAD`: Build Payload. `AC_BROWSERSTACK_APP_URL` and `AC_BROWSERSTACK_TEST_URL` will be auto generated. Please check [documentation](https://www.browserstack.com/docs/app-automate/api-reference/espresso/builds#execute-a-build) for more details about the payload.

## Running tests

Unit tests use RSpec and the Ruby standard library only (no Gemfile or Bundler).

```bash
gem install rspec
ruby test/test_main.rb
```

The run prints one line per test and a line coverage report for `main.rb` at the end. Tests never call the BrowserStack API or use the network, and only write inside a temporary directory.
