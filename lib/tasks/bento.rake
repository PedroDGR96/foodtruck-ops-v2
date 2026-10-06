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
      # Bug 2026-09-30. This used to be:
      #
      #   dir ||= File.join(ENV["BENTO_RUNTIME_DIR"].to_s, "memory") if ENV[...].present?
      #
      # The `.to_s` is what made it wrong. If BENTO_RUNTIME_DIR is set to
      # something that stringifies to empty -- nil, "" -- then `.to_s` yields ""
      # and File.join("", "memory") yields the ABSOLUTE path "/memory", which is
      # present, so the guard below never fired and the task went on to fail
      # later with a confusing "dir does not exist: /memory" naming a root
      # directory the operator never asked for.
      #
      # A caller that has no runtime dir configured is precisely the case the
      # guard exists to explain, so it has to reach the guard as blank rather
      # than as a made-up absolute path. Read it once, cleanly.
      runtime_dir = ENV["BENTO_RUNTIME_DIR"].to_s.strip
      dir ||= File.join(runtime_dir, "memory") unless runtime_dir.empty?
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

  namespace :storage do
    desc "Reclaim ActiveStorage bytes/rows leaked by transactional fixtures: rails 'bento:storage:sweep' (APPLY=1 to delete)"
    task sweep: :environment do
      # Dry run unless APPLY is set. This deletes files from the working tree, so
      # the safe answer has to be the one you get by default.
      apply = ActiveModel::Type::Boolean.new.cast(ENV.fetch("APPLY", "0"))
      result = BentoStorageSweep.call(dry_run: !apply)
      puts "bento:storage:sweep #{result.summary}"
      unless apply
        puts "bento:storage:sweep nothing was deleted; re-run with APPLY=1 to reclaim it"
      end
    rescue BentoStorageSweep::RefusedError => e
      # Non-zero exit so a timer or CI step notices the refusal instead of
      # treating it as a successful no-op.
      warn "bento:storage:sweep refused: #{e.message}"
      exit 1
    end
  end

  namespace :messages do
    desc "Conclude queued/running messages that will never be answered: rails 'bento:messages:reap[age_seconds]'"
    task :reap, [ :age_seconds ] => :environment do |_task, args|
      # A queued row can genuinely be mid-generation for minutes (the 27B slot
      # picks work up late), so the cutoff must sit far past the longest single
      # attempt (300s read timeout) plus retry backoff — never the ~30min mark.
      #
      # This task previously inlined its own update_all over every tenant. It now
      # delegates to BentoStuckMessageReaper so there is ONE implementation of
      # "this message is lost" -- see that class for why the old version was unsafe
      # (it ignored whether a reply already existed).
      age = (args[:age_seconds].presence || BentoStuckMessageReaper::STUCK_AFTER.to_i).to_i
      cutoff = age.seconds.ago
      reaped = 0
      Business.find_each do |business|
        Tenancy.with_business(business) do
          reaped += BentoStuckMessageReaper.new(stuck_after: age.seconds).call.reaped.size
        end
      end
      puts "bento:messages:reap reaped=#{reaped} age=#{age}s cutoff=#{cutoff.iso8601}"
    end
  end
end
