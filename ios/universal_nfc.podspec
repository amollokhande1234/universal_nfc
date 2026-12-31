Pod::Spec.new do |s|
  s.name             = 'universal_nfc'
  s.version          = '2.0.1'
  s.summary          = 'Read and write NFC tags from Flutter.'
  s.description      = 'The iOS part of universal_nfc: Core NFC reader sessions.'
  s.homepage         = 'https://pub.dev/packages/universal_nfc'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'universal_nfc' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.frameworks       = 'CoreNFC'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end
