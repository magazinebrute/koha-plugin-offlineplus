package Koha::Plugin::Pro::Koha::OfflinePlus;

use Modern::Perl;
use base qw(Koha::Plugins::Base);

use C4::Context;
use JSON qw(decode_json encode_json);
use Koha::DateUtils qw(dt_from_string);
use Koha::Email;
use Koha::Libraries;
use Koha::SMTP::Servers;

use Koha::Plugin::Pro::Koha::OfflinePlus::I18N;
use Koha::Plugin::Pro::Koha::OfflinePlus::Export;
use Koha::Plugin::Pro::Koha::OfflinePlus::Import;
use Koha::Plugin::Pro::Koha::OfflinePlus::Format qw(new_serial);

our $VERSION = '0.3.1';

# Where staff circulate when Koha can't be reached:
# the web app when the internet still works, the Windows app when it doesn't.
our $APP_URL         = 'https://offlineplus.koha.pro';
our $WINDOWS_APP_URL = 'https://github.com/magazinebrute/koha-plugin-offlineplus/releases/latest';

our $metadata = {
    name            => 'Koha OfflinePlus',
    author          => 'Koha OfflinePlus contributors',
    date_authored   => '2026-12-09',
    date_updated    => '2026-12-10',
    minimum_version => '24.05.00.000',
    maximum_version => undef,
    version         => $VERSION,
    description     => 'Offline circulation made simple: export a branch for offline circulation, '
        . 'import what staff did offline, and email a fresh export every week.',
};

sub new {
    my ( $class, $args ) = @_;
    $args->{metadata} = $metadata;
    $args->{metadata}->{class} = $class;
    return $class->SUPER::new($args);
}

# ---------------------------------------------------------------- languages

# The staff user's language (Koha's LANG, as plugin templates get it), as a translator.
sub _i18n {
    my ($self) = @_;
    return $self->{_i18n} //= Koha::Plugin::Pro::Koha::OfflinePlus::I18N->new( $self->_staff_lang );
}

sub _staff_lang {
    my ($self) = @_;
    my $lang = eval { require C4::Languages; C4::Languages::getlanguage( $self->{cgi} ) };
    return $lang || 'en';
}

# The first language enabled for the staff interface (the "language" system preference).
sub _koha_default_lang {
    my ($first) = split /,/, ( C4::Context->preference('language') // 'en' );
    return Koha::Plugin::Pro::Koha::OfflinePlus::I18N::resolve($first);
}

# Template variables every page needs: T for [% T.key %], i18n for strings with links in them.
sub _i18n_params {
    my ($self) = @_;
    my $T = $self->_i18n;
    return ( T => $T->table, i18n => $T );
}

# ---------------------------------------------------------------- tool page

sub tool {
    my ( $self, $args ) = @_;
    my $cgi = $self->{cgi};
    my $op  = $cgi->param('op') // '';
    my $branchcode = $cgi->param('branchcode') // '';

    if ( $op eq 'cud-export' && $branchcode ) {
        my $export = eval { Koha::Plugin::Pro::Koha::OfflinePlus::Export::build( plugin => $self, branchcode => $branchcode, expiry_days => $self->retrieve_data('expiry_days') ) };
        return $self->_tool_page( error => $self->_i18n->t( 'error_export_failed', error => _short_error($@) ), branchcode => $branchcode ) unless $export;
        $self->_log( $branchcode, 'download', undef, $export );
        print $cgi->header(
            -type       => 'application/gzip',
            -attachment => $export->{filename},
            -charset    => '',
        );
        binmode STDOUT;
        print $export->{bytes};
        return;
    }

    if ( $op eq 'cud-import' && $branchcode ) {
        my @files;
        my @names = $cgi->multi_param('files');
        my @fhs   = $cgi->upload('files');
        for my $i ( 0 .. $#fhs ) {
            my $fh = $fhs[$i] or next;
            binmode $fh;
            local $/;
            push @files, { name => "$names[$i]", bytes => scalar <$fh> };
        }
        return $self->_tool_page( error => $self->_i18n->t('error_no_files'), branchcode => $branchcode ) unless @files;
        my $report = Koha::Plugin::Pro::Koha::OfflinePlus::Import::run(
            plugin        => $self,
            branchcode    => $branchcode,
            files         => \@files,
            koc_loan_days => $self->retrieve_data('koc_loan_days') || 14,
            i18n          => $self->_i18n,
        );
        return $self->_tool_page( report => $report, branchcode => $branchcode );
    }

    return $self->_tool_page( branchcode => $branchcode );
}

sub _tool_page {
    my ( $self, %vars ) = @_;
    my $template = $self->get_template( { file => 'tool.tt' } );
    my %serials  = map { $_->{branchcode} => $_ } @{ $self->_branch_rows };
    $template->param(
        $self->_i18n_params,
        %vars,
        libraries => [ Koha::Libraries->search( {}, { order_by => 'branchname' } )->as_list ],
        serials   => \%serials,
        version   => $VERSION,
        app_url   => $APP_URL,
        windows_app_url => $WINDOWS_APP_URL,
    );
    $self->output_html( $template->output );
}

# ---------------------------------------------------------------- configuration

sub configure {
    my ( $self, $args ) = @_;
    my $cgi = $self->{cgi};

    if ( ( $cgi->param('op') // '' ) eq 'cud-save' ) {
        my @schedules;
        my %known = map { $_->{code} => 1 } @{ Koha::Plugin::Pro::Koha::OfflinePlus::I18N::languages() };
        for my $lib ( Koha::Libraries->search->as_list ) {
            my $code   = $lib->branchcode;
            my $emails = $cgi->param("emails_$code") // '';
            my @list   = grep { /^[^@\s,;]+@[^@\s,;]+\.[^@\s,;]+$/ } split /[\s,;]+/, $emails;
            next unless @list;
            my $day = $cgi->param("weekday_$code") // 1;
            $day = 1 unless $day =~ /^[1-7]$/;
            my $lang = $cgi->param("lang_$code") // '';
            $lang = _koha_default_lang() unless $known{$lang};
            push @schedules, { branchcode => $code, emails => \@list, weekday => 0 + $day, lang => $lang };
        }
        my $loan = $cgi->param('koc_loan_days') // 14;
        my $expiry = Koha::Plugin::Pro::Koha::OfflinePlus::Export::expiry_days( $cgi->param('expiry_days') );
        my $smtp = $cgi->param('smtp_server_id') // '';
        $smtp = '' unless $smtp =~ /^\d+$/;
        $self->store_data( {
            smtp_server_id => $smtp,
            schedules     => encode_json( \@schedules ),
            koc_loan_days => ( $loan =~ /^\d+$/ && $loan > 0 ? $loan : 14 ),
            expiry_days   => $expiry,
        } );
        if ( ( $cgi->param('send_now') // '' ) =~ /^(\w+)$/ ) {
            my $code = $1;
            my ($s) = grep { $_->{branchcode} eq $code } @schedules;
            my $ok  = $s ? eval { $self->_email_export($s); 1 } : 0;
            return $self->_configure_page( saved => 1, sent => $ok ? $code : undef,
                send_error => $ok ? undef : ( $s ? _short_error($@) : $self->_i18n->t('send_error_no_address') ) );
        }
        return $self->_configure_page( saved => 1 );
    }
    return $self->_configure_page;
}

sub _configure_page {
    my ( $self, %vars ) = @_;
    my $template  = $self->get_template( { file => 'configure.tt' } );
    my %schedules = map { $_->{branchcode} => $_ } @{ $self->_schedules };
    my $dbh       = C4::Context->dbh;
    my $log       = $dbh->selectall_arrayref(
        'SELECT * FROM ' . $self->get_qualified_table_name('log') . ' ORDER BY id DESC LIMIT 20',
        { Slice => {} } );
    my $T = $self->_i18n;
    $template->param(
        $self->_i18n_params,
        %vars,
        libraries     => [ Koha::Libraries->search( {}, { order_by => 'branchname' } )->as_list ],
        schedules     => \%schedules,
        weekdays      => [ map { { value => $_, name => $T->t("weekday_$_") } } 1 .. 7 ],
        languages     => Koha::Plugin::Pro::Koha::OfflinePlus::I18N::languages(),
        default_lang  => _koha_default_lang(),
        koc_loan_days => $self->retrieve_data('koc_loan_days') || 14,
        expiry_days   => Koha::Plugin::Pro::Koha::OfflinePlus::Export::expiry_days( $self->retrieve_data('expiry_days') ),
        max_expiry_days => $Koha::Plugin::Pro::Koha::OfflinePlus::Export::MAX_EXPIRY_DAYS,
        log           => $log,
        smtp_servers  => [ Koha::SMTP::Servers->search( {}, { order_by => 'name' } )->as_list ],
        smtp_server_id => $self->retrieve_data('smtp_server_id') // '',
        smtp_default  => $self->_default_smtp_label($T),
        app_url       => $APP_URL,
        windows_app_url => $WINDOWS_APP_URL,
    );
    $self->output_html( $template->output );
}

sub _schedules {
    my ($self) = @_;
    my $raw = $self->retrieve_data('schedules') or return [];
    return eval { decode_json($raw) } || [];
}

# ---------------------------------------------------------------- weekly email

# Run every night by misc/cronjobs/plugins_nightly.pl, which is in Koha's standard crontab.
sub cronjob_nightly {
    my ($self) = @_;
    my $today = dt_from_string()->day_of_week;    # 1 = Monday
    for my $s ( @{ $self->_schedules } ) {
        next unless $s->{weekday} == $today;
        eval { $self->_email_export($s); 1 } or warn "OfflinePlus: weekly export for $s->{branchcode} failed: " . _short_error($@) . "\n";
    }
}

sub _email_export {
    my ( $self, $s ) = @_;
    my $export  = Koha::Plugin::Pro::Koha::OfflinePlus::Export::build( plugin => $self, branchcode => $s->{branchcode}, expiry_days => $self->retrieve_data('expiry_days') );
    my $branch  = $export->{doc}{branch}{name};
    my $expires = substr( $export->{expires_at}, 0, 10 );
    my $T       = Koha::Plugin::Pro::Koha::OfflinePlus::I18N->new( $s->{lang} || _koha_default_lang() );

    my $email = Koha::Email->create( {
        to      => join( ',', @{ $s->{emails} } ),
        from    => C4::Context->preference('KohaAdminEmailAddress'),
        subject => $T->t( 'email_subject', branch => $branch ),
        text_body => $T->t(
            'email_body',
            branch          => $branch,
            app_url         => $APP_URL,
            windows_app_url => $WINDOWS_APP_URL,
            patrons         => $export->{doc}{counts}{patrons},
            items           => $export->{doc}{counts}{items},
            expires         => $expires,
        ),
    } );
    $email->attach(
        $export->{bytes},
        content_type => 'application/gzip',
        encoding     => 'base64',
        filename     => $export->{filename},
        disposition  => 'attachment',
    );
    $email->send_or_die( { transport => $self->_smtp_server->transport } );
    $self->_log( $s->{branchcode}, 'email', join( ', ', @{ $s->{emails} } ), $export );
}

# The server picked on the settings page, or Koha's default (the one marked default under
# Administration > SMTP servers, else Koha's built-in localhost:25).
sub _smtp_server {
    my ($self) = @_;
    my $id = $self->retrieve_data('smtp_server_id');
    if ( defined $id && length $id ) {
        my $server = Koha::SMTP::Servers->find($id);
        return $server if $server;
    }
    return Koha::SMTP::Servers->get_default;
}

sub _default_smtp_label {
    my ( $self, $T ) = @_;
    my $d = Koha::SMTP::Servers->get_default;
    return $d->id
        ? sprintf( '%s (%s:%s)', $d->name, $d->host, $d->port )
        : $T->t( 'smtp_builtin', host => $d->host, port => $d->port );
}

# First line of an error, without the stack trace.
sub _short_error {
    my $e = "" . ( shift // 'Unknown error' );
    $e =~ s/\s*Trace begun at .*//s;
    $e =~ s/ at \S+ line \d+\.?\s*$//s;
    return $e;
}

# ---------------------------------------------------------------- serials and bookkeeping

sub serial_for {
    my ( $self, $branchcode ) = @_;
    my $dbh   = C4::Context->dbh;
    my $table = $self->get_qualified_table_name('branches');
    my ($serial) = $dbh->selectrow_array( "SELECT serial FROM $table WHERE branchcode = ?", undef, $branchcode );
    return $serial if $serial;
    $dbh->do( "INSERT IGNORE INTO $table (branchcode, serial, created_on) VALUES (?, ?, NOW())", undef, $branchcode, new_serial() );
    ($serial) = $dbh->selectrow_array( "SELECT serial FROM $table WHERE branchcode = ?", undef, $branchcode );
    return $serial;
}

sub _branch_rows {
    my ($self) = @_;
    return C4::Context->dbh->selectall_arrayref(
        'SELECT * FROM ' . $self->get_qualified_table_name('branches'), { Slice => {} } );
}

# Ids already applied or deliberately skipped. Failed ones may be retried.
sub processed_ids {
    my ( $self, $ids ) = @_;
    return {} unless @$ids;
    my $dbh   = C4::Context->dbh;
    my $table = $self->get_qualified_table_name('processed');
    my %seen;
    while ( my @chunk = splice @$ids, 0, 500 ) {
        my $rows = $dbh->selectcol_arrayref(
            "SELECT id FROM $table WHERE status <> 'failed' AND id IN (" . join( ',', ('?') x @chunk ) . ')',
            undef, @chunk );
        $seen{$_} = 1 for @$rows;
    }
    return \%seen;
}

sub record_processed {
    my ( $self, $t, $serial, $status, $message ) = @_;
    my $table = $self->get_qualified_table_name('processed');
    C4::Context->dbh->do( qq{
        INSERT INTO $table (id, serial, workstation, type, cardnumber, barcode, txn_at, status, message, processed_on)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NOW())
        ON DUPLICATE KEY UPDATE status = VALUES(status), message = VALUES(message), processed_on = NOW()
    }, undef, $t->{id}, $serial, substr( $t->{workstation} // '', 0, 120 ), $t->{type},
        $t->{cardnumber}, $t->{barcode}, $t->{at}, $status, $message );
}

sub _log {
    my ( $self, $branchcode, $action, $recipients, $export ) = @_;
    my $table = $self->get_qualified_table_name('log');
    C4::Context->dbh->do(
        "INSERT INTO $table (branchcode, action, recipients, export_id, patrons, items, created_on) VALUES (?, ?, ?, ?, ?, ?, NOW())",
        undef, $branchcode, $action, $recipients, $export->{doc}{export_id},
        $export->{doc}{counts}{patrons}, $export->{doc}{counts}{items} );
}

# ---------------------------------------------------------------- install / upgrade / uninstall

sub install {
    my ( $self, $args ) = @_;
    my $dbh = C4::Context->dbh;
    my $branches  = $self->get_qualified_table_name('branches');
    my $processed = $self->get_qualified_table_name('processed');
    my $log       = $self->get_qualified_table_name('log');

    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $branches (
            branchcode VARCHAR(10) NOT NULL PRIMARY KEY,
            serial VARCHAR(40) NOT NULL UNIQUE,
            created_on DATETIME NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $processed (
            id CHAR(36) NOT NULL PRIMARY KEY,
            serial VARCHAR(40) NOT NULL,
            workstation VARCHAR(120),
            type VARCHAR(10) NOT NULL,
            cardnumber VARCHAR(32),
            barcode VARCHAR(32),
            txn_at VARCHAR(40),
            status VARCHAR(10) NOT NULL,
            message TEXT,
            processed_on DATETIME NOT NULL,
            KEY serial_idx (serial)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $log (
            id INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
            branchcode VARCHAR(10) NOT NULL,
            action VARCHAR(10) NOT NULL,
            recipients TEXT,
            export_id CHAR(36),
            patrons INT,
            items INT,
            created_on DATETIME NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });
    $self->store_data( { koc_loan_days => 14 } ) unless $self->retrieve_data('koc_loan_days');
    return 1;
}

sub upgrade { return 1 }

# Serials are kept on purpose: re-installing must not change a branch's serial.
sub uninstall {
    my ( $self, $args ) = @_;
    my $dbh = C4::Context->dbh;
    $dbh->do( 'DROP TABLE IF EXISTS ' . $self->get_qualified_table_name($_) ) for qw(processed log);
    return 1;
}

1;
