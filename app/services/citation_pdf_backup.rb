# frozen_string_literal: true

require 'csv'
require 'digest'
require 'json'

# Copies citation PDFs from Active Storage to a flat local directory for backup / RAG staging.
# Layout: BACKUP_DIR/#{id}.pdf, BACKUP_DIR/#{id}.json, BACKUP_DIR/manifest.csv
class CitationPdfBackup
  Result = Data.define(:downloaded, :skipped, :failed, :missing_blob) do
    def to_h
      { downloaded:, skipped:, failed:, missing_blob: }
    end

    alias to_hash to_h
  end

  MANIFEST_HEADERS = %w[
    citation_id type state title pub_year authors publication publisher doi publisher_url
    open_access original_filename content_type byte_size checksum blob_key backed_up_at
  ].freeze

  def self.call(...)
    new(...).call
  end

  def initialize(backup_dir:, dry_run: false, force: false, limit: nil)
    @backup_dir = Pathname.new(backup_dir)
    @dry_run = dry_run
    @force = force
    @limit = limit&.to_i
    @downloaded = 0
    @skipped = 0
    @failed = 0
    @missing_blob = 0
    @manifest_rows = []
  end

  def call
    prepare_backup_dir! unless dry_run
    process_citations
    write_manifest! unless dry_run
    Result.new(downloaded:, skipped:, failed:, missing_blob:)
  end

  private

  attr_reader :backup_dir, :dry_run, :force, :limit,
              :downloaded, :skipped, :failed, :missing_blob, :manifest_rows

  def prepare_backup_dir!
    if backup_dir.exist? && !backup_dir.directory?
      raise ArgumentError, "#{backup_dir} exists and is not a directory"
    end

    backup_dir.mkpath
  end

  def process_citations
    processed = 0
    # with_attached_pdf only eager-loads; joins(:pdf_attachment) limits to records that have a PDF.
    Citation.joins(:pdf_attachment)
            .includes(:authors, pdf_attachment: :blob)
            .find_each do |citation|
      break if limit&.positive? && processed >= limit

      process_citation(citation)
      processed += 1
    end
  end

  def process_citation(citation)
    blob = citation.pdf.blob
    unless blob
      @missing_blob += 1
      @failed += 1
      return
    end

    if !force && local_pdf_matches?(citation, blob)
      @skipped += 1
      write_sidecar!(citation, blob) unless dry_run
      record_manifest(citation, blob) unless dry_run
      return
    end

    if dry_run
      @downloaded += 1
      return
    end

    download_pdf!(citation, blob)
    write_sidecar!(citation, blob)
    record_manifest(citation, blob)
    @downloaded += 1
  rescue StandardError => e
    warn "CitationPdfBackup failed for citation #{citation.id}: #{e.class}: #{e.message}"
    @failed += 1
  end

  def local_pdf_matches?(citation, blob)
    path = pdf_path(citation, blob)
    return false unless path.exist?
    return false unless path.size == blob.byte_size

    Digest::MD5.file(path).base64digest == blob.checksum
  end

  def download_pdf!(citation, blob)
    path = pdf_path(citation, blob)
    partial = path.sub_ext("#{path.extname}.partial")

    blob.open do |file|
      File.open(partial, 'wb') { |out| IO.copy_stream(file, out) }
    end
    File.rename(partial, path)
  ensure
    FileUtils.rm_f(partial) if defined?(partial) && partial && File.exist?(partial)
  end

  def write_sidecar!(citation, blob)
    File.write(json_path(citation), JSON.pretty_generate(sidecar_payload(citation, blob)))
  end

  def record_manifest(citation, blob)
    payload = sidecar_payload(citation, blob)
    @manifest_rows << MANIFEST_HEADERS.map { |header| stringify_manifest_value(payload[header]) }
  end

  def write_manifest!
    temp = backup_dir.join('manifest.csv.partial')
    CSV.open(temp, 'w') do |csv|
      csv << MANIFEST_HEADERS
      manifest_rows.each { |row| csv << row }
    end
    File.rename(temp, backup_dir.join('manifest.csv'))
  end

  def sidecar_payload(citation, blob)
    {
      'citation_id' => citation.id,
      'type' => citation.type,
      'state' => citation.state,
      'title' => citation.title,
      'pub_year' => citation.pub_year,
      'authors' => citation.authors.sort_by(&:seniority).map(&:formatted),
      'publication' => citation.publication,
      'publisher' => citation.publisher,
      'doi' => citation.doi,
      'publisher_url' => citation.publisher_url,
      'open_access' => citation.open_access,
      'original_filename' => blob.filename.to_s,
      'content_type' => blob.content_type,
      'byte_size' => blob.byte_size,
      'checksum' => blob.checksum,
      'blob_key' => blob.key,
      'backed_up_at' => Time.current.iso8601
    }
  end

  def stringify_manifest_value(value)
    case value
    when Array then value.join('; ')
    when true, false then value.to_s
    else value
    end
  end

  def pdf_path(citation, blob)
    backup_dir.join("#{citation.id}#{extension_for(blob)}")
  end

  def json_path(citation)
    backup_dir.join("#{citation.id}.json")
  end

  def extension_for(blob)
    return '.pdf' if blob.content_type == 'application/pdf'

    ext = File.extname(blob.filename.to_s)
    return ext if ext.match?(/\A\.[A-Za-z0-9]+\z/)

    '.bin'
  end
end
