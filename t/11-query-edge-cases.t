use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use JSON::PP;
use Bioconda::Packages::DB;
use Bioconda::Packages;

# -------------------------------------------------------------------------
# Build a fixture database with more variety than t/03-query.t
# -------------------------------------------------------------------------
my $dir  = tempdir(CLEANUP => 1);
my $path = File::Spec->catfile($dir, 'fixture.json');

my $data = {
    meta => {
        generated_at   => '2026-11-24T00:00:00Z',
        recipes_commit => 'cafebabe',
        db_version     => '2026.11.1',
        package_count  => 4,
        removed_count  => 1,
    },
    packages => {
        samtools => {
            name => 'samtools', current_version => '1.25',
            summary => 'SAM/BAM/CRAM tools', license => 'MIT',
            noarch => undef, is_removed => JSON::PP::false,
            depends => {
                build => [{name=>'make'}],
                host  => [{name=>'zlib'},{name=>'htslib'}],
                run   => [{name=>'perl'}],
            },
            recipe_versions => ['1.24','1.25'],
        },
        multiqc => {
            name => 'multiqc', current_version => '1.35',
            summary => 'Aggregate bioinformatics results', license => 'GPL-3.0',
            noarch => 'python', is_removed => JSON::PP::false,
            depends => { build => [], host => [], run => [{name=>'python'},{name=>'zlib'}] },
        },
        'bwa-mem2' => {
            name => 'bwa-mem2', current_version => '2.2.1',
            summary => 'Fast sequence aligner', license => 'MIT',
            noarch => undef, is_removed => JSON::PP::false,
            depends => { build => [{name=>'zlib'}], host => [], run => [] },
        },
        oldtool => {
            name => 'oldtool', current_version => '0.1',
            summary => 'gone', license => 'MIT',
            is_removed => JSON::PP::true, removed_at => '2026-01-01T00:00:00Z',
            depends => { build => [], host => [], run => [{name=>'zlib'}] },
        },
    },
};
Bioconda::Packages::DB->save($path, $data);

my $bp = Bioconda::Packages->new(db => $path);

# -------------------------------------------------------------------------
# db_path and meta accessors
# -------------------------------------------------------------------------
is($bp->db_path, $path, 'db_path() returns the loaded path');

my $meta = $bp->meta;
is(ref $meta, 'HASH',          'meta() returns a hashref');
is($meta->{recipes_commit}, 'cafebabe', 'meta contains recipes_commit');
is($meta->{db_version},     '2026.11.1','meta contains db_version');

is($bp->db_version, '2026.11.1', 'db_version() convenience accessor');

# meta() on a database with no meta section returns empty hashref
{
    my $nometa_path = File::Spec->catfile($dir, 'nometa.json');
    Bioconda::Packages::DB->save($nometa_path, { packages => {} });
    my $bp2 = Bioconda::Packages->new(db => $nometa_path);
    is(ref $bp2->meta, 'HASH', 'meta() with no meta section returns HASH');
    is(scalar keys %{ $bp2->meta }, 0, 'meta() with no meta section is empty');
    is($bp2->db_version, undef, 'db_version() undef when meta missing');
}

# -------------------------------------------------------------------------
# exists() edge cases
# -------------------------------------------------------------------------
ok( $bp->exists('samtools'),  'exists basic');
ok( $bp->exists('SAMTOOLS'),  'exists case-insensitive upper');
ok( $bp->exists('SamTools'),  'exists case-insensitive mixed');
ok( $bp->exists(' samtools '), 'exists trims surrounding whitespace');
ok(!$bp->exists(undef),        'exists(undef) returns false, no crash');
ok(!$bp->exists(''),           'exists("") returns false');
ok(!$bp->exists('nope'),       'exists unknown package is false');

# -------------------------------------------------------------------------
# get() edge cases
# -------------------------------------------------------------------------
is($bp->get(undef),   undef, 'get(undef) returns undef');
is($bp->get('nope'),  undef, 'get unknown package returns undef');
is($bp->get('BWA-MEM2')->name, 'bwa-mem2', 'get case-insensitive normalises');

# -------------------------------------------------------------------------
# search() edge cases
# -------------------------------------------------------------------------

# Empty string matches everything (not removed by default)
my @all = $bp->search('');
is(scalar @all, 3, 'search("") matches all current packages');

# Regex object passed directly
my @re = $bp->search(qr/align/i);
is_deeply(\@re, ['bwa-mem2'], 'search accepts a compiled regex');

# Field 'license'
my @by_lic = $bp->search('GPL', fields => ['license']);
is_deeply(\@by_lic, ['multiqc'], 'search by license field');

# Field 'name' only
my @by_name = $bp->search('tools', fields => ['name']);
is_deeply(\@by_name, ['samtools'], 'search name-only field restriction');

# No results case
my @empty = $bp->search('xyzzy_no_such_package');
is_deeply(\@empty, [], 'search with no matches returns empty list');

# include_removed
my @with_rem = $bp->search('gone', include_removed => 1);
is_deeply(\@with_rem, ['oldtool'], 'search include_removed finds removed');

# search() croaks on undef query
eval { $bp->search(undef) };
like($@, qr/query/, 'search(undef) croaks with message mentioning query');

# -------------------------------------------------------------------------
# reverse_dependencies() edge cases
# -------------------------------------------------------------------------

# No matches
my @none = $bp->reverse_dependencies('no-such-dep');
is_deeply(\@none, [], 'reverse_dependencies with no matches returns empty list');

# Case-insensitive dependency lookup
my @ci = $bp->reverse_dependencies('ZLIB', kind => 'all');
is_deeply(\@ci, ['bwa-mem2','multiqc','samtools'], 'rdeps case-insensitive dep name');

# kind => 'build'
my @build_deps = $bp->reverse_dependencies('zlib', kind => 'build');
is_deeply(\@build_deps, ['bwa-mem2'], 'rdeps kind=build');

# kind => 'host'
my @host_deps = $bp->reverse_dependencies('zlib', kind => 'host');
is_deeply(\@host_deps, ['samtools'], 'rdeps kind=host');

# Default kind is 'run'
my @default_kind = $bp->reverse_dependencies('zlib');
is_deeply(\@default_kind, ['multiqc'], 'rdeps default kind is run');

# croaks on undef dependency
eval { $bp->reverse_dependencies(undef) };
like($@, qr/dependency/, 'reverse_dependencies(undef) croaks');

# -------------------------------------------------------------------------
# count() with an empty database
# -------------------------------------------------------------------------
{
    my $empty_path = File::Spec->catfile($dir, 'empty.json');
    Bioconda::Packages::DB->save($empty_path, { packages => {} });
    my $bpe = Bioconda::Packages->new(db => $empty_path);
    is($bpe->count, 0,    'count on empty db is 0');
    is($bpe->count(include_removed => 1), 0, 'count all on empty db is 0');
    is_deeply([$bpe->list],    [], 'list on empty db is empty');
    is_deeply([$bpe->removed], [], 'removed on empty db is empty');
    my %s = $bpe->stats;
    is($s{total},   0, 'stats total on empty db');
    is($s{current}, 0, 'stats current on empty db');
    is($s{removed}, 0, 'stats removed on empty db');
    is($s{noarch},  0, 'stats noarch on empty db');
}

done_testing;
