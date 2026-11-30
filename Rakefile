# frozen_string_literal: true

desc 'Check the Ruby device descriptions with Plod'
task :test do
  ruby 'exe/plod', 'check', *FileList['lib/Devices/*.rb']
end

task default: :test
