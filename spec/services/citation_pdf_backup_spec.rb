# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CitationPdfBackup do
  let(:backup_dir) { Dir.mktmpdir('citation_pdf_backup') }
  let(:website) { Website.find_by(name: 'lter') || Website.create!(name: 'lter', url: 'lter.kbs.msu.edu') }

  before { website }
  after { FileUtils.remove_entry(backup_dir) }

  def create_citation_with_pdf(title: 'Soil carbon', sur_name: 'Smith', pdf_body: '%PDF-1.4 backup')
    citation = ArticleCitation.create!(
      title:,
      pub_year: 2020,
      state: 'published',
      open_access: true,
      doi: '10.1000/example',
      publisher_url: 'https://example.org/paper',
      publication: 'Ecology',
      publisher: 'ESA',
      website:,
      authors: [Author.new(sur_name:, given_name: 'Jo', seniority: 1)]
    )
    citation.pdf.attach(
      io: StringIO.new(pdf_body),
      filename: 'paper.pdf',
      content_type: 'application/pdf'
    )
    citation
  end

  def pdf_path(citation)
    File.join(backup_dir, "#{citation.id}.pdf")
  end

  def json_path(citation)
    File.join(backup_dir, "#{citation.id}.json")
  end

  it 'writes pdf and sidecar json for citations with an attached pdf' do
    citation = create_citation_with_pdf

    result = described_class.call(backup_dir:)

    expect(result.to_h).to eq(downloaded: 1, skipped: 0, failed: 0, missing_blob: 0)
    expect(File.binread(pdf_path(citation))).to eq('%PDF-1.4 backup')

    meta = JSON.parse(File.read(json_path(citation)))
    expect(meta).to include(
      'citation_id' => citation.id,
      'type' => 'ArticleCitation',
      'state' => 'published',
      'title' => 'Soil carbon',
      'pub_year' => 2020,
      'authors' => ['Smith, J.'],
      'publication' => 'Ecology',
      'publisher' => 'ESA',
      'doi' => '10.1000/example',
      'publisher_url' => 'https://example.org/paper',
      'open_access' => true,
      'original_filename' => 'paper.pdf',
      'content_type' => 'application/pdf',
      'byte_size' => citation.pdf.byte_size,
      'checksum' => citation.pdf.checksum,
      'blob_key' => citation.pdf.blob.key
    )
    expect(meta['backed_up_at']).to be_present
  end

  it 'writes a manifest.csv summarizing the backed up citations' do
    citation = create_citation_with_pdf

    described_class.call(backup_dir:)

    rows = CSV.read(File.join(backup_dir, 'manifest.csv'), headers: true)
    expect(rows.size).to eq(1)
    expect(rows.first['citation_id']).to eq(citation.id.to_s)
    expect(rows.first['title']).to eq('Soil carbon')
    expect(rows.first['checksum']).to eq(citation.pdf.checksum)
  end

  it 'skips download when local pdf checksum already matches' do
    citation = create_citation_with_pdf
    described_class.call(backup_dir:)
    old = Time.now - 86_400
    File.utime(old, old, pdf_path(citation))

    result = described_class.call(backup_dir:)

    expect(result.to_h).to eq(downloaded: 0, skipped: 1, failed: 0, missing_blob: 0)
    expect(File.mtime(pdf_path(citation))).to be_within(1).of(old)
  end

  it 're-downloads when force is true' do
    citation = create_citation_with_pdf
    described_class.call(backup_dir:)
    old = Time.now - 86_400
    File.utime(old, old, pdf_path(citation))

    result = described_class.call(backup_dir:, force: true)

    expect(result.to_h).to eq(downloaded: 1, skipped: 0, failed: 0, missing_blob: 0)
    expect(File.mtime(pdf_path(citation))).to be > old
  end

  it 'ignores citations without an attached pdf' do
    ArticleCitation.create!(
      title: 'No pdf',
      pub_year: 2019,
      state: 'published',
      website:,
      authors: [Author.new(sur_name: 'Jones', given_name: 'Ann', seniority: 1)]
    )

    result = described_class.call(backup_dir:)

    expect(result.to_h).to eq(downloaded: 0, skipped: 0, failed: 0, missing_blob: 0)
    expect(Dir.glob(File.join(backup_dir, '*'))).to eq([File.join(backup_dir, 'manifest.csv')])
    expect(CSV.read(File.join(backup_dir, 'manifest.csv'))).to eq([CitationPdfBackup::MANIFEST_HEADERS])
  end

  it 'does not write files on dry run' do
    create_citation_with_pdf

    result = described_class.call(backup_dir:, dry_run: true)

    expect(result.to_h).to eq(downloaded: 1, skipped: 0, failed: 0, missing_blob: 0)
    expect(Dir.children(backup_dir)).to eq([])
  end

  it 'respects limit' do
    create_citation_with_pdf(title: 'One')
    create_citation_with_pdf(title: 'Two')

    result = described_class.call(backup_dir:, limit: 1)

    expect(result.downloaded).to eq(1)
    expect(Dir.glob(File.join(backup_dir, '*.pdf')).size).to eq(1)
  end

  it 'refreshes sidecar json on skip without rewriting the pdf' do
    citation = create_citation_with_pdf
    described_class.call(backup_dir:)
    citation.update!(title: 'Updated title')
    old = Time.now - 86_400
    File.utime(old, old, pdf_path(citation))

    described_class.call(backup_dir:)

    expect(File.mtime(pdf_path(citation))).to be_within(1).of(old)
    meta = JSON.parse(File.read(json_path(citation)))
    expect(meta['title']).to eq('Updated title')
  end

  it 'raises when backup_dir exists and is not a directory' do
    path = File.join(backup_dir, 'not-a-dir')
    File.write(path, 'nope')

    expect { described_class.call(backup_dir: path) }.to raise_error(ArgumentError, /not a directory/)
  end
end
