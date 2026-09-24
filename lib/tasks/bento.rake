namespace :bento do
  desc "Idempotently import diary markdown files as system messages: rails 'bento:import_diary[business_id,dir]'"
  task :import_diary, [ :business_id, :dir ] => :environment do |_task, args|
    business = Business.find(args.fetch(:business_id))
    result = DiaryImport.call(business, args.fetch(:dir))
    puts "bento:import_diary imported=#{result[:imported]} skipped=#{result[:skipped]} (dir=#{args[:dir]})"
  end

  namespace :memory do
    desc "Compact memory older than 365 days: rails 'bento:memory:compact[business_id]'"
    task :compact, [ :business_id ] => :environment do |_task, args|
      result = BentoMemoryCompactionJob.perform_now(args.fetch(:business_id))
      puts "bento:memory:compact archived=#{result[:archived]} skipped=#{result[:skipped]}"
    end

    desc "Export tenant messages to diary files: rails 'bento:memory:export[business_id,dir]'"
    task :export, [ :business_id, :dir ] => :environment do |_task, args|
      result = BentoMemoryExportJob.perform_now(args.fetch(:business_id), args.fetch(:dir))
      puts "bento:memory:export exported=#{result[:exported]} files=#{result[:files]}"
    end

    desc "Import road-authored diary lines: rails 'bento:memory:import[business_id,dir]'"
    task :import, [ :business_id, :dir ] => :environment do |_task, args|
      result = BentoMemoryImportJob.perform_now(args.fetch(:business_id), args.fetch(:dir))
      puts "bento:memory:import imported=#{result[:imported]} skipped=#{result[:skipped]}"
    end
  end

  desc "Sync canonical identity files into a runtime directory: rails 'bento:sync_identity[runtime_dir]'"
  task :sync_identity, [ :runtime_dir ] => :environment do |_task, args|
    result = BentoIdentitySyncJob.perform_now(
      source_dir: Rails.root.join("config/bento").to_s,
      runtime_dir: args.fetch(:runtime_dir)
    )
    puts "bento:sync_identity copied=#{result[:copied].join(',')} warnings=#{result[:warnings].join(',')}"
  end

  task purge_orphans: :environment do
    BentoOrphanBlobPurgeJob.perform_now
    puts "bento:purge_orphans done"
  end
end
