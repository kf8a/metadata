# frozen_string_literal: true

namespace :citation do
  desc 'load ris citation file'
  task :load, [:file] => [:environment] do |_t, args|
    pdf_folder = ENV.fetch("PDF_FOLDER", nil)
    Citation.from_ris("@import #{args[:file]}", pdf_folder)
  end

  desc 'Backup attached citation PDFs to a flat local directory (BACKUP_DIR or arg; DRY_RUN/FORCE/LIMIT env)'
  task :backup_pdfs, [:backup_dir] => :environment do |_t, args|
    backup_dir = args[:backup_dir].presence || ENV['BACKUP_DIR'].presence || Rails.root.join('tmp/citation_pdfs')
    dry_run = ENV['DRY_RUN'].present?
    force = ENV['FORCE'].present?
    limit = ENV['LIMIT'].presence&.to_i

    puts "Backing up citation PDFs to #{backup_dir}" \
         "#{' (dry run)' if dry_run}#{' (force)' if force}#{" limit=#{limit}" if limit}"

    result = CitationPdfBackup.call(backup_dir:, dry_run:, force:, limit:)
    puts "downloaded=#{result.downloaded} skipped=#{result.skipped} " \
         "failed=#{result.failed} missing_blob=#{result.missing_blob}"

    exit 1 if result.failed.positive?
  end
end
