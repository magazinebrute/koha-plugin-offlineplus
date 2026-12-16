#!/usr/bin/perl
# Uploading a newer .kpz over an installed plugin must keep everything staff set up.
#
# Koha (24.05+) loads the plugin with Koha::Plugins::Base->new, which runs install() the first
# time and upgrade() whenever the .kpz's version is newer than the one recorded in plugin_data.
# Nothing else runs on upload: uninstall() is never called. This test copies that logic, sets
# up a database the way a 0.3.x install left it (settings, serials, import history, email log),
# loads the current plugin over it, and checks that nothing was lost and the new columns exist.
#
# It needs a real MariaDB/MySQL, because the plugin's SQL is MySQL's. Give it one with
#   OFFLINEPLUS_TEST_DSN='dbi:mysql:database=koha_test;host=127.0.0.1' \
#   OFFLINEPLUS_TEST_USER=root OFFLINEPLUS_TEST_PASS=test prove -I. -It/lib t/upgrade.t
# Without OFFLINEPLUS_TEST_DSN it is skipped. CI runs it against a MariaDB service.
use strict;
use warnings;
use Test::More;

BEGIN {
    plan skip_all => 'set OFFLINEPLUS_TEST_DSN to a scratch MariaDB/MySQL database' unless $ENV{OFFLINEPLUS_TEST_DSN};
    eval { require DBI; 1 } or plan skip_all => 'DBI is not installed';
}

my $dbh = DBI->connect( $ENV{OFFLINEPLUS_TEST_DSN}, $ENV{OFFLINEPLUS_TEST_USER}, $ENV{OFFLINEPLUS_TEST_PASS},
    { RaiseError => 1, PrintError => 0, AutoCommit => 1, mysql_enable_utf8mb4 => 1 } )
    or BAIL_OUT('cannot connect');

# ---------------------------------------------------------------- just enough of Koha

BEGIN {
    # Koha modules the plugin uses but this test never calls.
    for my $m (qw(C4::Context C4::Circulation C4::Languages Koha Koha::DateUtils Koha::Email Koha::Libraries
        Koha::SMTP::Servers Koha::Account::Lines Koha::Checkouts Koha::Database Koha::Items Koha::Patrons
        Koha::AuthorisedValues Koha::Plugins::Base DateTime))
    {
        ( my $f = "$m.pm" ) =~ s{::}{/}g;
        $INC{$f} = __FILE__;
    }
}

package C4::Context {
    sub dbh        { $dbh }
    sub userenv    { { number => 51, branch => 'CPL' } }
    sub preference { undef }
    sub config     { 1 }
}

# Koha::Plugins::Base, as in Koha 24.05: new() decides between install() and upgrade().
package Koha::Plugins::Base {
    use List::Util qw(max);
    sub new {
        my ( $class, $args ) = @_;
        $args->{class} = $class;
        my $self = bless $args, $class;
        my $plugin_version   = $self->{metadata}{version};
        my $database_version = $self->retrieve_data('__INSTALLED_VERSION__') || 0;
        if ( $self->can('install') && !$self->retrieve_data('__INSTALLED__') ) {
            die "install failed\n" unless $self->install();
            $self->store_data( { __INSTALLED__ => 1, __ENABLED__ => 1, __INSTALLED_VERSION__ => $plugin_version } );
        } elsif ( $self->can('upgrade') ) {
            if ( _version_compare( $plugin_version, $database_version ) == 1 ) {
                die "upgrade failed\n" unless $self->upgrade();
                $self->store_data( { __INSTALLED_VERSION__ => $plugin_version } );
            }
        }
        return $self;
    }
    sub store_data {
        my ( $self, $data ) = @_;
        my $sth = C4::Context->dbh->prepare('REPLACE INTO plugin_data SET plugin_class = ?, plugin_key = ?, plugin_value = ?');
        $sth->execute( $self->{class}, $_, $data->{$_} ) for keys %$data;
    }
    sub retrieve_data {
        my ( $self, $key ) = @_;
        my ($v) = C4::Context->dbh->selectrow_array(
            'SELECT plugin_value FROM plugin_data WHERE plugin_class = ? AND plugin_key = ?', undef, $self->{class}, $key );
        return $v;
    }
    sub get_qualified_table_name { lc( join '_', split( '::', $_[0]{class} ), $_[1] ) }
    sub _version_compare {
        my @v1 = split /[.+:~-]/, ( shift || 0 );
        my @v2 = split /[.+:~-]/, ( shift || 0 );
        for ( my $i = 0 ; $i < max( scalar @v1, scalar @v2 ) ; $i++ ) {
            push @v1, 0 unless defined $v1[$i];
            push @v2, 0 unless defined $v2[$i];
            return 1  if int( $v1[$i] ) > int( $v2[$i] );
            return -1 if int( $v1[$i] ) < int( $v2[$i] );
        }
        return 0;
    }
}

package main;

require Koha::Plugin::Pro::Koha::OfflinePlus;
my $CLASS = 'Koha::Plugin::Pro::Koha::OfflinePlus';
my $V     = $Koha::Plugin::Pro::Koha::OfflinePlus::VERSION;
my ( $BR, $PR, $LOG ) = map { 'koha_plugin_pro_koha_offlineplus_' . $_ } qw(branches processed log);

sub reset_db {
    $dbh->do("DROP TABLE IF EXISTS $_") for $BR, $PR, $LOG, 'plugin_data';
    $dbh->do(q{CREATE TABLE plugin_data (
        plugin_class varchar(255) NOT NULL, plugin_key varchar(255) NOT NULL, plugin_value mediumtext DEFAULT NULL,
        PRIMARY KEY (plugin_class(191), plugin_key(191))) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci});
}
sub data    { $dbh->selectrow_array( 'SELECT plugin_value FROM plugin_data WHERE plugin_class = ? AND plugin_key = ?', undef, $CLASS, shift ) }
sub columns { [ map { $_->[0] } @{ $dbh->selectall_arrayref("SHOW COLUMNS FROM $_[0]") } ] }
sub dump_table {
    my ( $t, @cols ) = @_;
    $dbh->selectall_arrayref( 'SELECT ' . join( ',', @cols ) . " FROM $t ORDER BY 1", { Slice => {} } );
}

# What a 0.3.x install leaves behind: its tables exactly as 0.3.x created them, and its settings.
my %settings = (
    __INSTALLED__         => 1,
    __ENABLED__           => 1,
    __INSTALLED_VERSION__ => '0.3.2',
    schedules      => '[{"branchcode":"CPL","emails":["desk@school.example.org"],"weekday":3,"lang":"cy"}]',
    smtp_server_id => '2',
    koc_loan_days  => '21',
    expiry_days    => '10',
);
sub old_install {
    reset_db();
    $dbh->do("CREATE TABLE $BR (branchcode VARCHAR(10) NOT NULL PRIMARY KEY, serial VARCHAR(40) NOT NULL UNIQUE,
        created_on DATETIME NOT NULL) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
    $dbh->do("CREATE TABLE $PR (id CHAR(36) NOT NULL PRIMARY KEY, serial VARCHAR(40) NOT NULL, workstation VARCHAR(120),
        type VARCHAR(10) NOT NULL, cardnumber VARCHAR(32), barcode VARCHAR(32), txn_at VARCHAR(40), status VARCHAR(10) NOT NULL,
        message TEXT, processed_on DATETIME NOT NULL, KEY serial_idx (serial)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
    $dbh->do("CREATE TABLE $LOG (id INT NOT NULL AUTO_INCREMENT PRIMARY KEY, branchcode VARCHAR(10) NOT NULL, action VARCHAR(10) NOT NULL,
        recipients TEXT, export_id CHAR(36), patrons INT, items INT, created_on DATETIME NOT NULL)
        ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci");
    my $sth = $dbh->prepare('INSERT INTO plugin_data (plugin_class, plugin_key, plugin_value) VALUES (?, ?, ?)');
    $sth->execute( $CLASS, $_, $settings{$_} ) for sort keys %settings;
    $dbh->do("INSERT INTO $BR VALUES ('CPL', 'kp-11111111-1111-4111-8111-111111111111', '2026-12-01 09:00:00')");
    $dbh->do("INSERT INTO $BR VALUES ('FFL', 'kp-22222222-2222-4222-8222-222222222222', '2026-12-01 09:00:00')");
    my $p = $dbh->prepare("INSERT INTO $PR VALUES (?, 'kp-11111111-1111-4111-8111-111111111111', 'Front desk', ?, ?, ?, ?, ?, ?, ?)");
    $p->execute( 'tx-ok',     'checkout', '21000000012345', '31000000111111', '2026-12-09T10:00:00Z', 'applied', undef, '2026-12-10 08:00:00' );
    $p->execute( 'tx-failed', 'checkout', '21000000067890', '31000000333333', '2026-12-09T11:00:00Z', 'failed', 'No patron with card number 21000000067890.', '2026-12-10 08:00:00' );
    $p->execute( 'tx-note',   'checkout', '21000000012345', '31000000444444', '2026-12-09T12:00:00Z', 'applied', 'Checked out offline despite a warning: debt.', '2026-12-10 08:00:00' );
    $p->execute( 'tx-skip',   'checkout', '21000000012345', '31000000555555', '2026-12-09T13:00:00Z', 'skipped', 'Already checked out to this patron.', '2026-12-10 08:00:00' );
    $dbh->do("INSERT INTO $LOG (branchcode, action, recipients, export_id, patrons, items, created_on)
        VALUES ('CPL', 'email', 'desk\@school.example.org', 'e1', 120, 4300, '2026-12-08 02:00:00')");
}

my @PR_COLS  = qw(id serial workstation type cardnumber barcode txn_at status message processed_on);
my @LOG_COLS = qw(id branchcode action recipients export_id patrons items created_on);

subtest 'uploading the new .kpz over 0.3.2 keeps everything' => sub {
    old_install();
    my $before_br  = dump_table( $BR, qw(branchcode serial created_on) );
    my $before_pr  = dump_table( $PR, @PR_COLS );
    my $before_log = dump_table( $LOG, @LOG_COLS );

    my $plugin = $CLASS->new( { enable_plugins => 1 } );

    is data('__INSTALLED_VERSION__'), $V, "Koha records version $V";
    for my $k ( grep { $_ ne '__INSTALLED_VERSION__' } sort keys %settings ) {
        is data($k), $settings{$k}, "setting $k is unchanged";
    }
    is_deeply dump_table( $BR, qw(branchcode serial created_on) ), $before_br, 'branch serials are unchanged';
    is_deeply dump_table( $PR, @PR_COLS ), $before_pr, 'import history is unchanged';
    is_deeply dump_table( $LOG, @LOG_COLS ), $before_log, 'email and download log is unchanged';
    my $cols = columns($PR);
    ok( ( grep { $_ eq 'resolved_on' } @$cols ), 'resolved_on column added' );
    ok( ( grep { $_ eq 'resolved_by' } @$cols ), 'resolved_by column added' );

    # Loading it again (every page view does) changes nothing and does not upgrade again.
    $CLASS->new( { enable_plugins => 1 } );
    $plugin->upgrade;    # and running the upgrade twice is harmless
    is_deeply dump_table( $PR, @PR_COLS ), $before_pr, 'still unchanged after loading again';
    is data('koc_loan_days'), '21', 'loan days still as staff set them';
};

subtest 'needs attention list' => sub {
    my $plugin = $CLASS->new( { enable_plugins => 1 } );
    my $rows = $plugin->attention_rows;
    is_deeply [ sort map { $_->{id} } @$rows ], [qw(tx-failed tx-note)], 'failed rows and applied rows with a note, not clean or skipped ones';
    is $rows->[0]{branchcode}, 'CPL', 'library comes from the serial';
    is $plugin->attention_count, 2, 'count matches';
    is scalar @{ $plugin->attention_rows(1) }, 1, 'limit works';

    is $plugin->resolve_attention( ['tx-note', 'no-such-id'] ), 1, 'one row marked as resolved';
    is $plugin->resolve_attention( ['tx-note'] ), 0, 'resolving twice does nothing';
    is $plugin->attention_count, 1, 'resolved row leaves the list';
    my ( $by, $on ) = $dbh->selectrow_array("SELECT resolved_by, resolved_on FROM $PR WHERE id = 'tx-note'");
    is $by, 51, 'who resolved it is kept';
    ok $on, 'and when';

    # Importing the same row again (after a fix) starts it over.
    $plugin->record_processed( { id => 'tx-note', workstation => 'Front desk', type => 'checkout',
        cardnumber => '21000000012345', barcode => '31000000444444', at => '2026-12-09T12:00:00Z' },
        'kp-11111111-1111-4111-8111-111111111111', 'failed', 'Koha refused this: test' );
    is $plugin->attention_count, 2, 'a re-imported row that fails again is back on the list';
    $plugin->record_processed( { id => 'tx-failed', workstation => 'Front desk', type => 'checkout',
        cardnumber => '21000000067890', barcode => '31000000333333', at => '2026-12-09T11:00:00Z' },
        'kp-11111111-1111-4111-8111-111111111111', 'applied', undef );
    is $plugin->attention_count, 1, 'a failed row that goes through on retry leaves the list by itself';
    ok !$plugin->processed_ids( ['tx-note'] )->{'tx-note'}, 'failed rows are still retried on the next import';
};

subtest 'CSV cells' => sub {
    is Koha::Plugin::Pro::Koha::OfflinePlus::_csv_line( 'a', 'b,c', 'say "hi"', '=SUM(A1)', undef, '-1' ),
        q{a,"b,c","say ""hi""",'=SUM(A1),,'-1}, 'quoted, and formulas defused';
};

subtest 'a fresh install' => sub {
    reset_db();
    $CLASS->new( { enable_plugins => 1 } );
    is data('__INSTALLED__'), 1, 'installed';
    is data('__INSTALLED_VERSION__'), $V, 'version recorded';
    is data('koc_loan_days'), 14, 'default loan days';
    my $cols = columns($PR);
    ok( ( grep { $_ eq 'resolved_on' } @$cols ) && ( grep { $_ eq 'resolved_by' } @$cols ), 'new columns created' );
};

$dbh->do("DROP TABLE IF EXISTS $_") for $BR, $PR, $LOG, 'plugin_data';
done_testing;
