# scripts/scrape.rb
require 'sqlite3'
require 'httparty'
require 'nokogiri'

# Initialize SQLite database
db_file = 'test.db'
begin
  db = SQLite3::Database.new(db_file)
  db.results_as_hash = true # Easier to read query results

  # Create tables
  puts "Creating tables in #{db_file}..."
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS webpages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      title VARCHAR(255) NOT NULL,
      url VARCHAR(512) NOT NULL UNIQUE,
      content TEXT NOT NULL,
      created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS images (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      webpage_id INTEGER NOT NULL,
      image_data BLOB NOT NULL,
      original_url VARCHAR(512),
      mime_type VARCHAR(100),
      FOREIGN KEY (webpage_id) REFERENCES webpages(id) ON DELETE CASCADE
    );
  SQL

  # Verify table creation
  tables = db.execute("SELECT name FROM sqlite_master WHERE type='table';").map { |row| row['name'] }
  puts "Tables in database: #{tables}"
  unless tables.include?('webpages') && tables.include?('images')
    raise "Table creation failed: webpages or images table missing"
  end
rescue SQLite3::Exception => e
  puts "Failed to initialize database: #{e.message}"
  exit 1
end

# Scraper class
class WebpageScraper
  def initialize(url, db)
    @url = url
    @db = db
  end

  def scrape_and_save
    # Fetch and parse webpage
    response = HTTParty.get(@url, follow_redirects: true)
    unless response.success?
      puts "Failed to fetch #{@url}: #{response.code}"
      return false
    end

    doc = Nokogiri::HTML(response.body)
    title = doc.at('title')&.text || 'No Title'
    content = doc.at('body')&.inner_html || ''

    # Insert webpage
    @db.execute(
      'INSERT INTO webpages (title, url, content) VALUES (?, ?, ?)',
      [title, @url, content]
    )
    webpage_id = @db.last_insert_row_id
    puts "Saved webpage: ID=#{webpage_id}, Title=#{title}, URL=#{@url}"

    # Fetch and save images
    doc.css('img').each do |img|
      img_url = img['src']
      next unless img_url

      # Resolve relative URLs
      img_url = URI.join(@url, img_url).to_s
      img_response = HTTParty.get(img_url, follow_redirects: true)
      next unless img_response.success?

      @db.execute(
        'INSERT INTO images (webpage_id, image_data, original_url, mime_type) VALUES (?, ?, ?, ?)',
        [webpage_id, SQLite3::Blob.new(img_response.body), img_url, img_response.content_type]
      )
      puts "Saved image: URL=#{img_url}, MIME=#{img_response.content_type}"
    end

    true
  rescue SQLite3::Exception => e
    puts "Database error: #{e.message}"
    false
  rescue StandardError => e
    puts "Error scraping #{@url}: #{e.message}"
    false
  end
end

# Test the scraper
test_url = 'https://draft.rootisgod.com/2022/Creating-Workers-In-Octopus-Deploy-Using-KIND-to-Create-Local-K8S-Clusters/' # Replace with your test URL (e.g., 'https://www.rootisgod.com')
scraper = WebpageScraper.new(test_url, db)

puts "Testing webpage scraping and storage..."
if scraper.scrape_and_save
  puts "Scraping and saving successful!"
  # Verify data
  webpage = db.execute('SELECT id, title, url, content FROM webpages WHERE url = ?', test_url).first
  if webpage
    puts "Webpage: ID=#{webpage['id']}, Title=#{webpage['title']}, URL=#{webpage['url']}, Content (truncated)=#{webpage['content'][0..50]}..."
    images = db.execute('SELECT id, webpage_id, original_url, mime_type FROM images WHERE webpage_id = ?', webpage['id'])
    images.each do |img|
      puts "Image: ID=#{img['id']}, Webpage_ID=#{img['webpage_id']}, URL=#{img['original_url']}, MIME=#{img['mime_type']}"
    end
  else
    puts "No webpage found in database."
  end
else
  puts "Scraping or saving failed."
end

# Clean up
db.close