use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir tempfile);
use Bioconda::Packages::RecipeParser qw(parse_string parse_file);

# -------------------------------------------------------------------------
# Jinja filters: |upper and chained |lower|replace
# -------------------------------------------------------------------------
my $upper_filter = <<'YAML';
{% set name = "bwa" %}
package:
  name: {{ name|upper }}
  version: 2.0
YAML
is(parse_string($upper_filter)->{name}, 'BWA', '|upper filter works');

my $chained = <<'YAML';
{% set name = "My-Tool" %}
package:
  name: {{ name|lower|replace("-", "_") }}
  version: 1.0
YAML
is(parse_string($chained)->{name}, 'my_tool', 'chained |lower|replace filters');

# -------------------------------------------------------------------------
# Jinja ~ concatenation operator
# -------------------------------------------------------------------------
my $concat = <<'YAML';
{% set name = "prefix" %}
{% set suffix = "tool" %}
{% set full = name ~ "-" ~ suffix %}
package:
  name: {{ full }}
  version: 3.0
YAML
is(parse_string($concat)->{name}, 'prefix-tool', 'Jinja ~ concatenation');

# Number literal in Jinja set
my $num_lit = <<'YAML';
{% set build_num = 42 %}
package:
  name: numtest
  version: 1.0
build:
  number: {{ build_num }}
YAML
is(parse_string($num_lit)->{build_number}, '42', 'numeric Jinja literal');

# -------------------------------------------------------------------------
# Platform selectors stripped as inline comments
# -------------------------------------------------------------------------
my $selectors = <<'YAML';
package:
  name: condatool
  version: 1.0
requirements:
  run:
    - openssl  # [osx]
    - libssl    # [linux]
    - python
YAML
my $sel = parse_string($selectors);
my @run_names = map { $_->{name} } @{ $sel->{depends}{run} };
is_deeply(\@run_names, [qw(openssl libssl python)],
    'platform selectors stripped, deps preserved');

# -------------------------------------------------------------------------
# Folded scalar (>) does not leak into following keys
# -------------------------------------------------------------------------
my $fold = <<'YAML';
about:
  summary: short
  description: >
    this is folded
    across two lines
  license: Apache-2.0
requirements:
  run:
    - curl
package:
  name: foldtest
  version: 0.5
YAML
my $f = parse_string($fold);
is($f->{name},    'foldtest',     'name parsed after folded scalar');
is($f->{license}, 'Apache-2.0',  'license parsed after folded scalar');
is_deeply([map { $_->{name} } @{ $f->{depends}{run} }], ['curl'],
    'run deps after folded scalar not lost');

# -------------------------------------------------------------------------
# Block scalar with chomping indicator (|-) absorbed correctly
# -------------------------------------------------------------------------
my $chomp_block = <<'YAML';
about:
  summary: chomped
  description: |-
    no trailing newline here
  license: MIT
requirements:
  run:
    - zlib
package:
  name: chomptest
  version: 0.1
YAML
my $cb = parse_string($chomp_block);
is($cb->{name},    'chomptest', 'name after |- block scalar');
is($cb->{license}, 'MIT',       'license after |- block scalar');
is_deeply([map { $_->{name} } @{ $cb->{depends}{run} }], ['zlib'],
    'run deps after |- block scalar');

# -------------------------------------------------------------------------
# noarch field captured
# -------------------------------------------------------------------------
my $noarch_recipe = <<'YAML';
package:
  name: pytools
  version: 2.1
build:
  noarch: python
requirements:
  run:
    - python
YAML
is(parse_string($noarch_recipe)->{noarch}, 'python', 'noarch field captured');

# -------------------------------------------------------------------------
# Multi-output recipe: outputs captured, package_names includes them
# -------------------------------------------------------------------------
my $multi_out = <<'YAML';
{% set version = "1.0" %}
package:
  name: htslib
  version: {{ version }}

outputs:
  - name: htslib
  - name: htslib-static
  - name: libhts

requirements:
  run:
    - zlib

about:
  license: MIT
YAML
my $mo = parse_string($multi_out);
is($mo->{name}, 'htslib', 'multi-output: package name');
is_deeply($mo->{outputs}, [qw(htslib htslib-static libhts)],
    'multi-output: outputs list');
is_deeply($mo->{package_names}, [qw(htslib htslib-static libhts)],
    'multi-output: package_names union');

# -------------------------------------------------------------------------
# about fields: license_family, dev_url, doc_url
# -------------------------------------------------------------------------
my $about_fields = <<'YAML';
package:
  name: extras
  version: 0.1
about:
  license: MIT
  license_family: MIT
  home: https://example.com/extras
  dev_url: https://github.com/example/extras
  doc_url: https://extras.readthedocs.io
YAML
my $af = parse_string($about_fields);
is($af->{license_family}, 'MIT',                             'license_family');
is($af->{dev_url},        'https://github.com/example/extras', 'dev_url');
is($af->{doc_url},        'https://extras.readthedocs.io',   'doc_url');

# -------------------------------------------------------------------------
# URL with '#' in home is not split as a comment
# -------------------------------------------------------------------------
my $url_hash = <<'YAML';
package:
  name: hashurl
  version: 1.0
about:
  home: https://example.com/page#section
  license: MIT
YAML
is(parse_string($url_hash)->{home}, 'https://example.com/page#section',
    'URL with # fragment preserved in home');

# -------------------------------------------------------------------------
# Dependency with no constraint (name only)
# -------------------------------------------------------------------------
my $no_constraint = <<'YAML';
package:
  name: simple
  version: 1.0
requirements:
  run:
    - zlib
    - python >=3.9
YAML
my $nc = parse_string($no_constraint);
my ($zlib) = grep { $_->{name} eq 'zlib'   } @{ $nc->{depends}{run} };
my ($py)   = grep { $_->{name} eq 'python' } @{ $nc->{depends}{run} };
is($zlib->{constraint}, undef,    'dep without constraint has undef constraint');
is($py->{constraint},   '>=3.9',  'dep with constraint captured');

# -------------------------------------------------------------------------
# Missing package section generates warning
# -------------------------------------------------------------------------
my $no_pkg = <<'YAML';
about:
  license: MIT
requirements:
  run:
    - zlib
YAML
my $np = parse_string($no_pkg);
ok(grep({ /name/ } @{ $np->{warnings} }), 'warning when package name missing');

# -------------------------------------------------------------------------
# Missing version on a single-output recipe generates warning
# -------------------------------------------------------------------------
my $no_ver = <<'YAML';
package:
  name: noversion
about:
  license: MIT
YAML
my $nv = parse_string($no_ver);
ok(grep({ /version/ } @{ $nv->{warnings} }), 'warning when version missing');
is($nv->{name}, 'noversion', 'name still parsed when version missing');

# -------------------------------------------------------------------------
# Unresolvable Jinja in name generates warning
# -------------------------------------------------------------------------
my $bad_name = <<'YAML';
package:
  name: {{ unknown_var }}
  version: 1.0
YAML
my $bn = parse_string($bad_name);
ok(grep({ /name/ } @{ $bn->{warnings} }), 'warning for unresolved Jinja in name');

# -------------------------------------------------------------------------
# parse_file(): skip when :encoding(UTF-8) PerlIO layer is unavailable
# (can happen when a cross-architecture Encode.bundle is first in @INC)
# -------------------------------------------------------------------------
my $encoding_ok = do {
    local $@;
    open(my $fh, '<:encoding(UTF-8)', $^O eq 'MSWin32' ? 'NUL' : '/dev/null')
        or 0;
};

SKIP: {
    skip 'encoding(UTF-8) PerlIO layer not available on this system', 3
        unless $encoding_ok;

    my $dir = tempdir(CLEANUP => 1);
    my $fname = File::Spec->catfile($dir, 'recipe.yaml');
    open my $fh, '>', $fname or die "write $fname: $!";
    print $fh <<'YAML';
package:
  name: fromfile
  version: 9.9
about:
  license: BSD
YAML
    close $fh;

    my $pf = parse_file($fname);
    is($pf->{name},    'fromfile', 'parse_file: name');
    is($pf->{version}, '9.9',      'parse_file: version');
    is($pf->{license}, 'BSD',      'parse_file: license');
}

# parse_file() always dies on a missing file — encoding layer state irrelevant
eval { parse_file('/nonexistent/path/to/meta.yaml') };
like($@, qr/Cannot read recipe/, 'parse_file dies on missing file');

done_testing;
