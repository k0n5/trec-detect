This pipeline looks for TREC-supporting reads from WGS, i.e. outward facing 
reads mapping at the RSS side of compatible V, D, and J segments. It also 
estimates T cell fractions in the data using the ImmuneLENS package.

# TREC calling
*Load and pre-filter alignments*
Only primary, non-duplicate, mapped alignments are kept. Any read with more than
one supplementary alignment on either mate is dropped, since this makes 
split-read geometry ambiguous. All downstream coordinates and per-read 
aligned-base counts come from CIGAR strings directly.

*Find circle-supporting read*
Two kinds of evidence are collected:
- Discordant pairs: same-chromosome primary alignments whose strands point 
  outward relative to the reference (the orientation expected when the 
  underlying template is circular).
- Split reads: primary + supplementary alignment on the same chromosome and 
  strand, where the order on the read is flipped relative to the order on the 
  reference (downstream-then-upstream on +, upstream-then-downstream on -). 
  The mate must then sit on the opposite strand, inside the inferred circle 
  interval.

*Quality filter*
Each candidate pair must satisfy:
- MAPQ ≥ 40 on both reads
- ≤ 15 mismatches total across the pair
- ≤ 20% unaligned bases across the pair
- breakpoint-to-breakpoint distance ≥ 1000 bp
Those thresholds are configurable via --min_mapq, --max_nm, 
--max_unaligned_frac, --min_distance.

*Require a plausible V(D)J rearrangement*
Each retained pair contributes two breakpoints, which are intersected with 
800-bp windows flanking V, D, and J recombination signal sequences 
(bcrtcr_regions_named_windows800_260519.tsv). A pair is kept only if: both 
breakpoints land in windows from the same locus (TCRA/TCRD, TCRB, TCRG, IGH, 
IGL, or IGK), and the two segments form one of the canonical combinable pairs: 
V–J, V–D, or D–J.

# Requirements
I have not tested the minimal version, but this works on my system:
- GATK 4.2.6
- run_analyses:
  - R 4.5.2
  - ImmuneLENS 1.0.3 (https://github.com/McGranahanLab/ImmuneLENS)
  - TcellExTRECT 1.0.3 (https://github.com/McGranahanLab/TcellExTRECT)
  - GenomicAlignments 1.46
  - data.table 1.18.2.1
  - dplyr 1.2.0
  - tidyr 1.3.2
  - Rsamtools 2.26.0
  - IRanges 2.44.0
  - GenomicRanges 1.62.1
  
A docker container with all tools required to run this can be found at: 
https://hub.docker.com/r/k0n5/aou-kh-v2

# Input Files
- run_analyses.R: wrapper running TREC detection and ImmuneLENS
- immunelens_regions_hg38_extended_260503.bed: Hg38 coordinates for 
  TCRA/TCRB/TCRG/TCRD/IGH/IGK/IGL, taking the regions that ImmuneLENS uses for
  coverage estimation (plus extending them a little)
- bcrtcr_regions_named_windows800_260519.tsv: regions flanking the 800bp RSS-
  containing neighborhoods of V, D, and J segments

# Step 1: Extracting the reads in the TCR/BCR regions
Running GATK (version 4.2.6) PrintReads to extract reads overlapping the regions 
specified in immunelens_regions_hg38_extended_260503.bed. Running samtools index
after that because ImmuneLENS downstream will need it. On All of Us, this runs
single-threaded with 4GB RAM per sample. 

```
/path/to/gatk-4.2.6.0/gatk \ 
  --java-options "-Xmx1500m" PrintReads \
  -I /path/to/cram_file.cram \
  -L /path/to/immunelens_regions_hg38_extended_260503.bed \
  -R /path/to/reference_genome.fa \
  --create-output-bam-index false \
  --disable-tool-default-read-filters \
  --read-filter NotDuplicateReadFilter \
  --gcs-project-for-requester-pays $GOOGLE_PROJECT \
  --cloud-prefetch-buffer 0 \
  --cloud-index-prefetch-buffer 0 \
  -O /path/to/extracted/bam_file.bam
samtools quickcheck /path/to/extracted/bam_file.bam
samtools index /path/to/extracted/bam_file.bam
```

# Step 2: Detecting TREC reads + running ImmuneLENS
run_analyses.R is a wrapper that reads the extracted bam file, runs TREC
detection and ImmuneLENS (plus some other analyses based on its flags, see
below). On All of Us data, I run this single-threaded with 8GB of RAM. This will
fail with OOM on a few samples, I retry with 16GB, 24GB, ... accordingly.  

The core TREC calling output files (from --run_find_trec_krec) are:
- /path/to/trec/output/sample_prefix.circle_reads.tsv
- /path/to/trec/output/sample_prefix.circle_summary.tsv
- /path/to/trec/output/sample_prefix.discordant_reads.tsv
- /path/to/trec/output/sample_prefix.split_reads.tsv

Some QC output files are:
- /path/to/trec/output/sample_prefix.properpair_mapping_stats.tsv (from --run_bam_mapping_stats)
- /path/to/trec/output/sample_prefix.region_read_counts.tsv (from --run_bam_read_counts)

The ImmuneLENS output files (from --run_immunelens) are:
- /path/to/trec/output/sample_prefix.ImmuneLENS.<IGH/TCRA/TCRB/TCRG>.cell_fractions.tsv
- /path/to/trec/output/sample_prefix.ImmuneLENS.<IGH/TCRA/TCRB/TCRG>.segment_fractions.tsv
- /path/to/trec/output/sample_prefix.ImmuneLENS.<IGH/TCRA/TCRB/TCRG>.model_output.tsv

```
Rscript run_analyses.R \
  /path/to/extracted/bam_file.bam \
  /path/to/immunelens_regions_hg38_extended_260503.bed \
  /path/to/bcrtcr_regions_named_windows800_260519.tsv \
  /path/to/trec/output/sample_prefix \
  put_sample_name_here \
  --run_extrect FALSE \
  --run_immunelens TRUE \
  --run_bam_read_counts TRUE \
  --run_bam_mapping_stats TRUE \
  --run_find_trec_krec TRUE \
  --make_circle_funnel FALSE \
  --run_find_dup_del FALSE
```

