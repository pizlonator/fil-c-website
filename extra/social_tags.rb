#!/usr/bin/env ruby
# frozen_string_literal: true

#
# extra/social_tags.rb -- generate Open Graph / Twitter Card meta tags for one
# page of the Fil-C website.
#
# Usage: ruby extra/social_tags.rb <markdown-file> <title>
#
#   <markdown-file>  path to the page's markdown source (e.g. source/index.md)
#   <title>          the page title, exactly as it appears in <title>
#
# Prints ONLY the meta tag block for that page to stdout, one tag per line,
# 4-space indented, in the same style as the rest of the generated <head>.
# Diagnostics go to stderr.
#
# Why: X.com (Twitter) will not render a link preview card at all unless the
# page has at least <meta name="twitter:card" content="..."> in its <head>.
# The card title/description come from twitter:title/twitter:description,
# which fall back to og:title/og:description when the twitter: variants are
# absent, so the minimal correct tag set is twitter:card + og:title +
# og:description.
#
# Every page also gets the shared card preview image (the white "Fil-C"
# wordmark on the site's red, website/fil-c-card.png), as og:image +
# og:image:width/height/alt and twitter:image + twitter:image:alt. The
# og:image:width/height values are read from the actual PNG's IHDR chunk
# rather than hardcoded, so they stay correct if the image is regenerated at
# a different size. If the image is missing or is not a PNG, the image tags
# are omitted (with a complaint on stderr) and the rest of the block still
# goes out.
#
# build.sh writes this output to a temp file and then cats it into the page,
# so the tag text never passes through shell expansion (descriptions may
# contain backticks, $, etc.). Dependency-free: only stdlib 'cgi' is used.

require 'cgi'

Encoding.default_external = Encoding::UTF_8

MAX_DESCRIPTION_LENGTH = 200

# Shared card preview image (white "Fil-C" wordmark on the site's red).
# CARD_IMAGE_FILE is relative to the project root, where build.sh runs; the
# URL is absolute because crawlers prefer an absolute og:image. The domain
# below is the site's confirmed deployment domain: https://fil-c.org/fil.css
# and https://fil-c.org/index.html are byte-for-byte identical to the files
# this build produces.
CARD_IMAGE_FILE = 'website/fil-c-card.png'
CARD_IMAGE_URL = 'https://fil-c.org/fil-c-card.png'
CARD_IMAGE_ALT = 'White Fil-C wordmark on a red background'

# The first 8 bytes of every PNG.
PNG_SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze

# Named HTML entities we know how to turn into literal characters. Entities
# that are not in this table (and are not numeric) are left verbatim, with a
# warning on stderr, rather than being mangled.
NAMED_ENTITIES = {
  'amp'    => '&',
  'lt'     => '<',
  'gt'     => '>',
  'quot'   => '"',
  'apos'   => "'",
  'nbsp'   => "\u00a0",
  'bull'   => "\u2022",
  'middot' => "\u00b7",
  'mdash'  => "\u2014",
  'ndash'  => "\u2013",
  'hellip' => "\u2026",
  'lsquo'  => "\u2018",
  'rsquo'  => "\u2019",
  'ldquo'  => "\u201c",
  'rdquo'  => "\u201d",
  'copy'   => "\u00a9",
  'reg'    => "\u00ae",
  'trade'  => "\u2122",
  'deg'    => "\u00b0",
  'plusmn' => "\u00b1",
  'times'  => "\u00d7",
  'divide' => "\u00f7",
  'laquo'  => "\u00ab",
  'raquo'  => "\u00bb",
  'sect'   => "\u00a7",
  'para'   => "\u00b6",
  'dagger' => "\u2020",
  'prime'  => "\u2032",
  'larr'   => "\u2190",
  'rarr'   => "\u2192",
  'uarr'   => "\u2191",
  'darr'   => "\u2193",
  'harr'   => "\u2194",
  'infin'  => "\u221e",
  'ne'     => "\u2260",
  'le'     => "\u2264",
  'ge'     => "\u2265",
  'asymp'  => "\u2248",
}.freeze

def die(msg)
  warn "social_tags: #{msg}"
  exit 1
end

def blank_line?(line)
  line.strip.empty?
end

# ATX heading, e.g. "# Fil-C" or "### Foo". Requires whitespace after the
# #'s, matching how the markdown converter treats headings (so a paragraph
# line like "#include <x>" is not mistaken for a heading).
def heading_line?(line)
  line.match?(/\A\#{1,6}\s/)
end

# Horizontal rule: a line consisting only of -, _, *, or =.
def hr_line?(line)
  line.match?(/\A[-_=]+\z/)
end

# An image-only line, e.g. "![alt](picture.png)". Such lines carry no text.
def image_only_line?(line)
  line.match?(/\A!\[[^\]]*\]\([^)]*\)\z/)
end

# A raw HTML block starts on a line that begins with '<' in column 0.
def html_block_start?(line)
  line.match?(/\A</)
end

# True if, after stripping all raw HTML tags, the block has no text at all
# (e.g. a <div> wrapping an <img>, where even the alt text lives inside tags).
def html_block_without_text?(block_lines)
  block_lines.join("\n").gsub(/<[^>]*>/m, '').strip.empty?
end

# Strip a leading list marker ("- ", "* ", "+ ", "1. ", "1) ") or blockquote
# marker ("> ") if that's how the block starts, plus blockquote markers on
# continuation lines.
def strip_leading_markers(lines)
  first = lines.first.sub(/\A\s*(?:[-*+]|\d+[.)])\s+/, '').sub(/\A\s*>\s?/, '')
  rest = lines[1..].map { |line| line.sub(/\A\s*>\s?/, '') }
  ([first] + rest).join("\n")
end

def decode_numeric_entity(code)
  cp = code.match?(/\Ax/i) ? code[1..].to_i(16) : code.to_i
  return nil if cp <= 0 || cp > 0x10FFFF || (0xD800..0xDFFF).cover?(cp)

  [cp].pack('U')
end

# Turn HTML entities into literal characters, BEFORE final HTML escaping.
# Unknown named entities are left verbatim and reported on stderr.
def decode_entities(text)
  unmapped = []
  result = text.gsub(/&(#x?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]*);/) do |match|
    entity = Regexp.last_match(1)
    if entity.start_with?('#')
      decoded = decode_numeric_entity(entity[1..])
      decoded || match
    elsif NAMED_ENTITIES.key?(entity)
      NAMED_ENTITIES[entity]
    else
      unmapped << entity
      match
    end
  end
  unmapped.uniq.each do |entity|
    warn "social_tags: unknown entity &#{entity}; left verbatim"
  end
  result
end

# Convert a markdown paragraph to one line of plain text.
def markdown_to_plain_text(block_lines)
  text = strip_leading_markers(block_lines)

  # Backslash escapes first, so escaped markdown punctuation survives the
  # steps below (e.g. X86\_64 keeps its underscore).
  text = text.gsub(/\\([\\`*_{}\[\]()#+\-.!>|~])/) { Regexp.last_match(1) }

  # Protect code spans: keep their content verbatim, out of the way of the
  # emphasis/link processing, via placeholders.
  code_spans = []
  text = text.gsub(/(`+)([^`]*?)\1/) do
    code_spans << Regexp.last_match(2)
    "\x00#{code_spans.size - 1}\x00"
  end
  text = text.gsub('`', '') # any unpaired backticks

  # Remove images entirely.
  text = text.gsub(/!\[[^\]]*\](?:\([^)]*\)|\[[^\]]*\])?/, '')

  # Inline links [text](url) -> text.
  text = text.gsub(/\[([^\]]*)\]\(\s*[^)]*\)/) { Regexp.last_match(1) }

  # Reference-style links [text][ref] -> text; drop [^footnote] markers;
  # any remaining [text] -> text.
  text = text.gsub(/\[([^\]]+)\]\[[^\]]*\]/) { Regexp.last_match(1) }
  text = text.gsub(/\[\^[^\]]*\]/, '')
  text = text.gsub(/\[([^\]]+)\]/) { Regexp.last_match(1) }

  # Emphasis and bold: *x*, **x**, _x_, __x__ -> x. Single underscores inside
  # words (foo_bar, X86_64) are left alone; stray asterisks are dropped.
  text = text.gsub(/\*\*([^*]+)\*\*/, '\1')
  text = text.gsub(/\*([^*]+)\*/, '\1')
  text = text.gsub(/__([^_]+)__/, '\1')
  text = text.gsub(/(?<![\w\\])_([^_]+)_(?!\w)/, '\1')
  text = text.gsub('*', '')

  # Strip raw HTML tags.
  text = text.gsub(/<[^>]*>/m, '')

  # Collapse all whitespace runs to single spaces.
  text = text.gsub(/\s+/, ' ').strip

  # Restore code span contents (after collapsing, so their spacing survives).
  text = text.gsub(/\x00(\d+)\x00/) { code_spans[Regexp.last_match(1).to_i] }

  # Entities -> literal characters, before the final HTML escaping.
  decode_entities(text).strip
end

# Find the first paragraph of the markdown source as plain text. Skips
# anything that cannot open a prose paragraph: blank lines, ATX headings,
# horizontal rules, image-only lines, and raw HTML blocks that carry no text
# (like the <div>/<img> wrappers used for photos).
def extract_description(lines)
  blocks = []
  current = []
  lines.each do |line|
    if blank_line?(line)
      blocks << current unless current.empty?
      current = []
    else
      current << line
    end
  end
  blocks << current unless current.empty?

  blocks.each do |block|
    next if heading_line?(block.first)
    next if block.size == 1 && (hr_line?(block.first) || image_only_line?(block.first))
    next if html_block_start?(block.first) && html_block_without_text?(block)

    description = markdown_to_plain_text(block)
    return description unless description.empty?
    # A block that only contained markup (e.g. a lone link) falls through to
    # the next block.
  end

  nil
end

def truncate(description)
  # Reserve one character for the ellipsis so the final description is at
  # most MAX_DESCRIPTION_LENGTH characters, UTF-8-aware (String#length).
  return description if description.length <= MAX_DESCRIPTION_LENGTH

  cut = description[0, MAX_DESCRIPTION_LENGTH - 1]
  if (space = cut.rindex(/\s/))
    cut = cut[0, space]
  end
  cut.sub(/\s+\z/, '') + "\u2026"
end

# Read a PNG's pixel dimensions from its IHDR chunk, which always sits at a
# fixed offset: bytes 16-23 of the file are two big-endian uint32s (width,
# height). Reading the 24-byte header is therefore enough; no image library
# needed. Returns [width, height], or nil (after a complaint on stderr) if
# the file is missing or is not a PNG.
def png_dimensions(path)
  unless File.file?(path)
    warn "social_tags: #{path}: card image not found; omitting og:image"
    return nil
  end

  header = File.binread(path, 24)
  if header.nil? || header.bytesize != 24 || !header.start_with?(PNG_SIGNATURE)
    warn "social_tags: #{path}: not a PNG file; omitting og:image"
    return nil
  end

  width, height = header.unpack('@16N2')
  if width.nil? || width.zero? || height.nil? || height.zero?
    warn "social_tags: #{path}: bogus IHDR dimensions #{width}x#{height}; omitting og:image"
    return nil
  end

  [width, height]
end

# ---------------------------------------------------------------------------

md_path = ARGV[0]
title = ARGV[1]

die 'usage: ruby extra/social_tags.rb <markdown-file> <title>' if md_path.nil? || title.nil?
die "#{md_path}: no such file" unless File.file?(md_path)

$stdout.set_encoding(Encoding::UTF_8)
$stderr.set_encoding(Encoding::UTF_8)

description = extract_description(File.read(md_path, encoding: 'UTF-8').lines.map(&:chomp))

# Read once; both the og: and twitter: image tags need it.
card_dims = png_dimensions(CARD_IMAGE_FILE)

puts %(    <meta property="og:title" content="#{CGI.escapeHTML(title)}">)
unless description.nil? || description.empty?
  puts %(    <meta property="og:description" content="#{CGI.escapeHTML(truncate(description))}">)
else
  warn "social_tags: #{md_path}: no paragraph text found; omitting og:description"
end
puts '    <meta property="og:site_name" content="Fil-C">'
puts '    <meta property="og:type" content="website">'

if card_dims
  card_width, card_height = card_dims
  puts %(    <meta property="og:image" content="#{CARD_IMAGE_URL}">)
  puts %(    <meta property="og:image:width" content="#{card_width}">)
  puts %(    <meta property="og:image:height" content="#{card_height}">)
  puts %(    <meta property="og:image:alt" content="#{CGI.escapeHTML(CARD_IMAGE_ALT)}">)
end

puts '    <meta name="twitter:card" content="summary">'

if card_dims
  puts %(    <meta name="twitter:image" content="#{CARD_IMAGE_URL}">)
  puts %(    <meta name="twitter:image:alt" content="#{CGI.escapeHTML(CARD_IMAGE_ALT)}">)
end
