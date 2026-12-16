package Koha::Plugin::Pro::Koha::OfflinePlus::Import;

# Replays KohaPlus transactions (and Koha .koc files) through Koha's circulation.
# See "How the plugin applies a transactions file" in docs/format.md.

use Modern::Perl;
use C4::Context;
use C4::Circulation qw(AddIssue AddReturn AddRenewal);
use DateTime;
use Koha::Account::Lines;
use Koha::Checkouts;
use Koha::Database;
use Koha::DateUtils qw(dt_from_string);
use Koha::Items;
use Koha::Patrons;

use Koha::Plugin::Pro::Koha::OfflinePlus::I18N;
use Koha::Plugin::Pro::Koha::OfflinePlus::Format qw(
    decode_file check_transactions_doc parse_koc merge_transactions parse_rfc3339
);

# files: [ { name => 'x.json', bytes => '...' }, ... ]
# branchcode: the branch picked in the dropdown (used for .koc files, checked against serials).
# i18n: an OfflinePlus::I18N translator for the report's messages (English if left out).
# Returns a report hashref for the template.
sub run {
    my (%args)     = @_;
    my $plugin     = $args{plugin};
    my $branchcode = $args{branchcode};
    my $loan_days  = $args{koc_loan_days} || 14;
    my $T          = $args{i18n} || Koha::Plugin::Pro::Koha::OfflinePlus::I18N->new('en');

    my $serial = $plugin->serial_for($branchcode);
    my ( @batches, @file_errors );

    for my $f ( @{ $args{files} } ) {
        my ( $kind, $payload ) = eval { decode_file( $f->{bytes}, $T ) };
        if ( my $e = $@ ) { push @file_errors, { file => $f->{name}, errors => [$e] }; next }

        if ( $kind eq 'koc' ) {
            my $offset = DateTime->now( time_zone => C4::Context->tz )->offset;
            my ( $tx, $bad ) = parse_koc( $payload, offset_seconds => $offset, loan_days => $loan_days, i18n => $T );
            push @file_errors, { file => $f->{name}, errors => $bad } if @$bad;
            push @batches, { workstation => "$f->{name} (.koc)", transactions => $tx, file => $f->{name} };
            next;
        }

        my @errs = check_transactions_doc( $payload, $T );
        if ( !@errs && $payload->{serial} ne $serial ) {
            push @errs, $T->t( 'import_wrong_branch', branch => $payload->{branch}{name} // $T->t('another_branch') );
        }
        if (@errs) { push @file_errors, { file => $f->{name}, errors => \@errs }; next }
        push @batches, {
            workstation  => $payload->{workstation}{name},
            transactions => $payload->{transactions},
            file         => $f->{name},
        };
    }

    my $seen = $plugin->processed_ids( [ map { $_->{id} } map { @{ $_->{transactions} } } @batches ] );
    my ( $merged, $dupes ) = merge_transactions( \@batches, $seen );

    my $userenv = C4::Context->userenv;
    local $userenv->{branch} = $branchcode if $userenv;

    my %issued_here;    # barcode => cardnumber, for checkouts made by this import
    my %by_ws;
    for my $t (@$merged) {
        my ( $status, $message ) = _apply( $t, $branchcode, \%issued_here, $T );
        $plugin->record_processed( $t, $serial, $status, $message );
        my $ws = $by_ws{ $t->{workstation} } //= { name => $t->{workstation}, applied => 0, failed => 0, skipped => 0, problems => [] };
        $ws->{$status}++;
        # Failed and skipped rows, and applied ones that carry a note worth a look.
        push @{ $ws->{problems} }, { %$t, status => $status, message => $message }
            if $status ne 'applied' || ( defined $message && length $message );
    }

    return {
        files        => scalar @{ $args{files} },
        file_errors  => \@file_errors,
        duplicates   => $dupes,
        workstations => [ sort { $a->{name} cmp $b->{name} } values %by_ws ],
        total        => scalar @$merged,
    };
}

sub _apply {
    my ( $t, $branchcode, $issued_here, $T ) = @_;
    my ( $status, $message ) = ( 'applied', undef );
    eval {
        Koha::Database->schema->txn_do( sub {
            ( $status, $message ) = _apply_one( $t, $branchcode, $issued_here, $T );
        } );
        1;
    } or do {
        my $e = "$@";
        $e =~ s/ at \S+ line \d+.*//s;
        ( $status, $message ) = ( 'failed', $T->t( 'koha_refused', error => $e ) );
    };
    return ( $status, $message );
}

sub _apply_one {
    my ( $t, $branchcode, $issued_here, $T ) = @_;
    my $at = _dt( $t->{at} );

    if ( $t->{type} eq 'return' ) {
        my $item = Koha::Items->search( { barcode => $t->{barcode} } )->next
            or return ( 'failed', $T->t( 'no_item', barcode => $t->{barcode} ) );
        my ( $done, $msgs ) = AddReturn( $t->{barcode}, $branchcode, undef, $at );
        delete $issued_here->{ $t->{barcode} };
        return ( 'applied', $msgs && $msgs->{NotIssued} ? $T->t('return_not_out') : undef );
    }

    my $patron = Koha::Patrons->search( { cardnumber => $t->{cardnumber} } )->next
        or return ( 'failed', $T->t( 'no_patron', card => $t->{cardnumber} ) );

    if ( $t->{type} eq 'payment' ) {
        my @lines;
        if ( ref $t->{charge_ids} eq 'ARRAY' && @{ $t->{charge_ids} } ) {
            @lines = Koha::Account::Lines->search( {
                accountlines_id   => { -in => $t->{charge_ids} },
                borrowernumber    => $patron->borrowernumber,
                amountoutstanding => { '>' => 0 },
            } )->as_list;
        }
        $patron->account->pay( {
            amount       => $t->{amount},
            type         => 'PAYMENT',
            payment_type => $t->{payment_type},
            note         => $t->{note},
            library_id   => $branchcode,
            interface    => 'intranet',
            ( @lines ? ( lines => \@lines ) : () ),
        } );
        return ( 'applied', undef );
    }

    my $item = Koha::Items->search( { barcode => $t->{barcode} } )->next
        or return ( 'failed', $T->t( 'no_item', barcode => $t->{barcode} ) );
    my $due = dt_from_string( "$t->{due_date} 23:59:00", 'sql' );

    if ( $t->{type} eq 'renew' ) {
        my $checkout = Koha::Checkouts->search( { itemnumber => $item->itemnumber } )->next;
        return ( 'failed', $T->t('renew_not_out') ) unless $checkout;
        return ( 'failed', $T->t('renew_other_patron') )
            unless $checkout->borrowernumber == $patron->borrowernumber;
        _renew( $patron, $item, $branchcode, $due, $at );
        return ( 'applied', undef );
    }

    # checkout
    my $current = Koha::Checkouts->search( { itemnumber => $item->itemnumber } )->next;
    if ($current) {
        if ( $current->borrowernumber == $patron->borrowernumber ) {
            return ( 'skipped', $T->t('already_out') );
        }
        if ( my $other = $issued_here->{ $t->{barcode} } ) {
            return ( 'failed', $T->t( 'conflict', card => $other ) );
        }
        AddReturn( $t->{barcode}, $branchcode, undef, $at );
    }
    my @notes;
    push @notes, $T->t('note_lost') if $item->itemlost;
    push @notes, $T->t('note_withdrawn') if $item->withdrawn;
    push @notes, $T->t( 'note_override', warnings => join( ', ', @{ $t->{warnings} } ) )
        if $t->{override} && ref $t->{warnings} eq 'ARRAY' && @{ $t->{warnings} };
    AddIssue( $patron, $t->{barcode}, $due, undef, $at );
    $issued_here->{ $t->{barcode} } = $t->{cardnumber};
    return ( 'applied', @notes ? join( ' ', @notes ) : undef );
}

sub _renew {
    my ( $patron, $item, $branchcode, $due, $at ) = @_;
    AddRenewal( {
        borrowernumber  => $patron->borrowernumber,
        itemnumber      => $item->itemnumber,
        branch          => $branchcode,
        datedue         => $due,
        lastreneweddate => $at,
        seen            => 1,
    } );
}

sub _dt {
    my $p  = parse_rfc3339(shift);
    my $tz = delete $p->{tz};
    return DateTime->new( %$p, time_zone => $tz )->set_time_zone( C4::Context->tz );
}

1;
