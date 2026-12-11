#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - entrada do plugin no WHM
# Instalado em: /usr/local/cpanel/whostmgr/docroot/cgi/mailinsight/index.cgi (root 0755)

use strict;
use warnings;
use lib ( $ENV{MI_HOME} || '/usr/local/mailinsight' ) . '/lib';
use lib '/usr/local/cpanel';    # Cpanel::Template (layout do WHM)

use MailInsight::WHM::App ();

MailInsight::WHM::App->new->run;
exit 0;
