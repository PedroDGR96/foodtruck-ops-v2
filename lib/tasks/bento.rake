namespace :bento do
  desc "Idempotently import diary markdown files as system messages: rails 'bento:import_diary[business_id,dir]'"
  task :import_diary, [ :business_id, :dir ] => :environment do |_task, args|
    business = Business.find(args.fetch(:business_id))
    result = DiaryImport.call(business, args.fetch(:dir))
    puts "bento:import_diary imported=#{result[:imported]} skipped=#{result[:skipped]} (dir=#{args[:dir]})"
  end
end
