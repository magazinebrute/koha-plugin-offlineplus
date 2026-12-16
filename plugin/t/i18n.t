#!/usr/bin/perl
# Tests for the translation catalogues and, when Template Toolkit is installed, the templates
# rendered in every language. Run from plugin/: prove -I. -It/lib t/
use strict;
use warnings;
use utf8;
use Test::More;
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;

use Koha::Plugin::Pro::Koha::OfflinePlus::I18N;
use Koha::Plugin::Pro::Koha::OfflinePlus::Format qw(check_transactions_doc decode_file parse_koc);

my $I = 'Koha::Plugin::Pro::Koha::OfflinePlus::I18N';
my $langs = $I->can('languages')->();
my @codes = map { $_->{code} } @$langs;

subtest 'picking a language' => sub {
    is $I->can('resolve')->('es-ES'), 'es', 'region falls back to the base language';
    is $I->can('resolve')->('fr_CA'), 'fr', 'underscore tags work';
    is $I->can('resolve')->('cy-GB'), 'cy';
    is $I->can('resolve')->('de-DE'), 'en', 'unknown languages use English';
    is $I->can('resolve')->(undef),   'en';
    is $I->can('resolve')->('../en'), 'en', 'no path tricks';
    is $codes[0], 'en', 'English is listed first';
    is_deeply [ sort grep { $_ ne 'en' } @codes ], [qw(cy es fr ga gd)], 'ships es fr cy gd ga';
};

subtest 'lookups' => sub {
    my $es = $I->new('es-ES');
    is $es->code, 'es';
    is $es->t( 'ws_applied', count => 3 ), '3 aplicadas';
    is $es->t( 'ws_applied', { count => 3 } ), '3 aplicadas', 'Template Toolkit style hashref';
    is $es->t('no_such_key'), 'no_such_key', 'unknown keys show the key';
    is $es->t('tx_bad_id'), 'La transacción {n} no tiene un identificador válido.', 'missing placeholders stay visible';
    my $en = $I->new('en');
    is $en->html( 'web_body', app_link => '<a>x</a>' ),
        'If your Koha server is down but the internet is up, open <a>x</a> in any browser and drop in your KohaPlus file. Nothing to install.';
    like $en->html('down_heading'), qr/can&#39;t/, 'translation text is escaped, placeholders are not';
    # A key missing from a language falls back to English, key by key.
    my $gd = $I->new('gd');
    local $gd->{t}{crumb_home};
    my $saved = Koha::Plugin::Pro::Koha::OfflinePlus::I18N::_file('gd')->{crumb_home};
    delete Koha::Plugin::Pro::Koha::OfflinePlus::I18N::_file('gd')->{crumb_home};
    is $I->new('gd')->t('crumb_home'), 'Home', 'missing key falls back to English';
    Koha::Plugin::Pro::Koha::OfflinePlus::I18N::_file('gd')->{crumb_home} = $saved;
    is $I->new('gd')->t('crumb_home'), 'Dachaigh';
};

subtest 'catalogues agree with English' => sub {
    my $en = $I->new('en')->table;
    my %ph = map { $_ => join ',', sort $en->{$_} =~ /\{(\w+)\}/g } keys %$en;
    for my $code ( grep { $_ ne 'en' } @codes ) {
        my $file = File::Spec->catfile( $Koha::Plugin::Pro::Koha::OfflinePlus::I18N::DIR, "$code.json" );
        open my $fh, '<:raw', $file or die $!;
        my $raw = JSON->new->utf8->decode( do { local $/; <$fh> } );
        my @extra = grep { !exists $en->{$_} } keys %$raw;
        is_deeply \@extra, [], "$code has no keys English lacks";
        my @missing = grep { !/^_/ && !exists $raw->{$_} } keys %$en;
        is_deeply [ sort @missing ], [], "$code translates every key";
        for my $k ( grep { !/^_/ } keys %$raw ) {
            is join( ',', sort $raw->{$k} =~ /\{(\w+)\}/g ), $ph{$k}, "$code $k keeps its placeholders"
                or last;
        }
    }
};

subtest 'format messages are translated' => sub {
    my $fr = $I->new('fr');
    is_deeply [ check_transactions_doc( 'x', $fr ) ], ['Ce n\'est pas un objet JSON.'];
    eval { decode_file( '', $fr ) };
    is $@, "Le fichier est vide.\n";
    my ( undef, $bad ) = parse_koc( "2026-12-08 10:00:00\tbogus\t1\n", i18n => $I->new('cy') );
    is_deeply $bad, ["Llinell 1: gweithred anhysbys 'bogus'."];
};

SKIP: {
    skip 'Template Toolkit is not installed', 1 unless eval { require Template; 1 };
    subtest 'templates render in every language' => sub {
        my $stubs = tempdir( CLEANUP => 1 );
        for my $inc (qw(doc-head-open.inc doc-head-close.inc header.inc cat-search.inc csrf-token.inc intranet-bottom.inc)) {
            open my $fh, '>', "$stubs/$inc" or die $!;
            close $fh;
        }
        my $dir = File::Spec->catdir( $FindBin::Bin, '..', 'Koha', 'Plugin', 'Pro', 'Koha', 'OfflinePlus' );
        my $tt  = Template->new( { INCLUDE_PATH => [ $dir, $stubs ], ENCODING => 'utf8' } ) or die Template->error;
        my %common = (
            app_url => 'https://offlineplus.koha.pro', windows_app_url => 'https://example.org/win?a=1&b=2',
            CLASS => 'Koha::Plugin::Pro::Koha::OfflinePlus', version => '0.2.0',
            libraries => [ { branchcode => 'CPL', branchname => 'Centerville <Main>' } ],
        );
        for my $code (@codes) {
            my $T = $I->new($code);
            my %vars = ( %common, T => $T->table, i18n => $T );
            my $out = '';
            $tt->process( 'tool.tt', {
                %vars, serials => { CPL => { serial => 'kp-x' } }, error => 'Oops',
                report => { total => 2, files => 1, duplicates => 1, file_errors => [],
                    workstations => [ { name => 'Desk 1', applied => 1, skipped => 0, failed => 1,
                        problems => [ { at => 't', type => 'renew', cardnumber => '1', barcode => '2', status => 'failed', message => 'm' } ] } ] },
                resolved => 2, attention_total => 3,
                attention => [ { id => 'a-1', processed_on => '2026-12-10 08:00:00', branchcode => 'CPL', workstation => 'Desk <1>',
                    txn_at => 't', type => 'checkout', cardnumber => '21 0', barcode => '3&1', status => 'failed', message => 'No <patron>' } ],
            }, \$out ) or die $tt->error;
            like $out, qr/name="resolve" value="a-1"/, "$code tool.tt lists rows that need attention";
            like $out, qr/findborrower=21%200"/, 'card number is URL-encoded in its link';
            like $out, qr/q=3%261"/, 'barcode is URL-encoded in its link';
            like $out, qr/No &lt;patron&gt;/, 'messages are escaped';
            like $out, qr/op=attention-csv/, 'CSV download is offered';
            unlike $out, qr/\{\w+\}/, "$code tool.tt fills every placeholder";
            my $heading = $T->t('step2_heading') =~ s/'/&#39;/gr;
            like $out, qr/\Q$heading\E/, "$code tool.tt is translated";
            like $out, qr{href="https://example.org/win\?a=1&amp;b=2"}, 'link inside a translated sentence is escaped once';
            unlike $out, qr/&lt;a href/, 'link is not double-escaped';
            like $out, qr/Centerville &lt;Main&gt;/, 'library names are escaped';

            $out = '';
            $tt->process( 'configure.tt', {
                %vars, schedules => { CPL => { emails => ['a@b.c'], weekday => 3, lang => 'cy' } },
                weekdays => [ map { { value => $_, name => $T->t("weekday_$_") } } 1 .. 7 ],
                languages => $langs, default_lang => 'en', log => [ { action => 'email', created_on => 'x' } ],
                smtp_servers => [], smtp_default => 'localhost:25', koc_loan_days => 14, saved => 1,
            }, \$out ) or die $tt->error;
            unlike $out, qr/\{\w+\}/, "$code configure.tt fills every placeholder";
            like $out, qr/<option value="cy" selected>Cymraeg<\/option>/, 'saved email language is selected';
            like $out, qr/\Q@{[ $T->t('weekday_3') ]}\E/, 'weekday names are translated';
        }
    };
}

done_testing;
