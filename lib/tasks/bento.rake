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

    desc "Bidirectional bridge (export then import): rails 'bento:memory:sync[business_id,dir]'"
    task :sync, [ :business_id, :dir ] => :environment do |_task, args|
      business = Business.find_by(id: args[:business_id])
      raise "bento:memory:sync needs a business_id (Business.find_by(id: ...)) found nothing for #{args[:business_id].inspect}" unless business

      dir = args[:dir].presence
      dir ||= File.join(ENV["BENTO_RUNTIME_DIR"].to_s, "memory") if ENV["BENTO_RUNTIME_DIR"].present?
      if dir.blank?
        raise "bento:memory:sync needs a dir argument or BENTO_RUNTIME_DIR (dir=#{dir.inspect})"
      end

      dir = File.expand_path(dir)
      raise "bento:memory:sync dir does not exist: #{dir}" unless File.directory?(dir)

      exported = BentoMemoryExportJob.perform_now(business.id, dir)
      imported = BentoMemoryImportJob.perform_now(business.id, dir)
      puts "bento:memory:sync exported=#{exported[:exported]} imported=#{imported[:imported]} files=#{exported[:files]}/#{imported[:files]} (dir=#{dir})"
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
