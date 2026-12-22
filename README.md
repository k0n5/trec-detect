# trec-detect

This pipeline looks for TREC-supporting reads from WGS, i.e. outward facing 
reads mapping at the RSS side of compatible V, D, and J segments. It also 
estimates T cell fractions in the data using the ImmuneLENS package.

## Background
When a T or B cell rearranges its antigen receptor genes, V(D)J recombination 
joins two gene segments and cuts out the DNA between them. The excised DNA is 
ligated into a small circle: a T cell receptor excision circle (TREC) at the 
TCR loci, or a kappa-deleting recombination excision circle (KREC) at the 
immunoglobulin kappa locus. These circles are not copied when the cell divides, 
so they are diluted with every division. Their abundance in blood therefore 
reflects how many recently produced, little-divided lymphocytes are present, 
and is used as a marker of thymic output (TRECs) and bone marrow B cell output 
(KRECs), for example in newborn screening for severe immunodeficiencies.

TRECs and KRECs are usually measured with a dedicated qPCR assay. Many large 
cohorts have blood-derived whole-genome sequencing but no such assay. In WGS, 
a read pair that spans the junction of an excision circle maps to the linear 
reference with a characteristic signature: outward-facing mates or a 
"jump-back" split read, with both ends next to the recombination signal 
sequences (RSS) of two compatible gene segments. Counting these reads gives an 
excision circle readout from existing WGS data, without additional lab work, 
and for all TCR and immunoglobulin loci at once.

![Overview of the TREC calling approach, shown for the TCRA locus](fig-01.png)

## TREC calling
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
(VDJ_flanking_800bp_windows.tsv). A pair is kept only if: both 
breakpoints land in windows from the same locus (TCRA/TCRD, TCRB, TCRG, IGH, 
IGL, or IGK), and the two segments form one of the canonical combinable pairs: 
V–J, V–D, or D–J.

## Requirements
I have not tested the minimal versions, but the pipeline works with the two
sets of versions below: my local system and the docker image.

| Tool / package | Local system | Docker image (k0n5/aou-kh-v2:1.5) |
|---|---|---|
| GATK (step 1) | 4.2.6 | 4.2.6.0 |
| samtools (step 1) | 1.23 | 1.19.2 |
| R | 4.5.2 | 4.4.2 |
| Bioconductor | 3.22 | 3.20 |
| ImmuneLENS (https://github.com/McGranahanLab/ImmuneLENS) | 1.0.3 | 1.0.3 |
| TcellExTRECT (https://github.com/McGranahanLab/TcellExTRECT) | 1.0.3 | 1.0.3 |
| GenomicAlignments | 1.46.0 | 1.42.0 |
| Rsamtools | 2.26.0 | 2.22.0 |
| GenomicRanges | 1.62.1 | 1.58.0 |
| IRanges | 2.44.0 | 2.40.1 |
| rtracklayer | 1.70.1 | 1.66.0 |
| data.table | 1.18.2.1 | 1.18.4 |
| dplyr | 1.2.0 | 1.2.1 |
| tidyr | 1.3.2 | 1.3.2 |

A docker container with all tools required to run this can be found at: 
https://hub.docker.com/r/k0n5/aou-kh-v2. It is built from the Dockerfile in 
this repository. The Dockerfile only pins R (4.4.2) and GATK (4.2.6.0); 
samtools comes from the base image's package manager and the R packages from 
CRAN / Bioconductor 3.20 at build time, so a rebuild can give newer versions 
than the ones listed above.

## Input Files
- run_analyses.R: wrapper running TREC detection and ImmuneLENS
- BCR_TCR_regions.bed: hg38 coordinates for 
  TCRA/TCRB/TCRG/TCRD/IGH/IGK/IGL, taking the regions that ImmuneLENS uses for
  coverage estimation (plus extending them a little)
- VDJ_flanking_800bp_windows.tsv: regions flanking the 800bp RSS-
  containing neighborhoods of V, D, and J segments

## Step 1: Extracting the reads in the TCR/BCR regions
Running GATK (version 4.2.6) PrintReads to extract reads overlapping the regions 
specified in BCR_TCR_regions.bed. Running samtools index
after that because ImmuneLENS downstream will need it. On All of Us, this runs
single-threaded with 4GB RAM per sample. 

```
/path/to/gatk-4.2.6.0/gatk \
  --java-options "-Xmx1500m" PrintReads \
  -I /path/to/cram_file.cram \
  -L /path/to/BCR_TCR_regions.bed \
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

## Step 2: Detecting TREC reads + running ImmuneLENS
run_analyses.R is a wrapper that reads the extracted bam file, runs TREC
detection and ImmuneLENS (plus some other analyses based on its flags, see
below). On All of Us data, I run this single-threaded with 8GB of RAM. This will
fail with OOM on a few samples, I retry with 16GB, 24GB, ... accordingly.  

```
Rscript run_analyses.R \
  /path/to/extracted/bam_file.bam \
  /path/to/BCR_TCR_regions.bed \
  /path/to/VDJ_flanking_800bp_windows.tsv \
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

### Arguments
The five positional arguments are always required and must come in this order:

| Position | Argument | Description |
|---|---|---|
| 1 | BAM file | Indexed BAM with the reads extracted in step 1 |
| 2 | Regions BED | BCR_TCR_regions.bed. Used to annotate reads with the locus they map to, for the per-region read counts and for the funnel table |
| 3 | Windows TSV | VDJ_flanking_800bp_windows.tsv. The RSS-flanking windows used to decide whether a circle-type read connects compatible segments |
| 4 | Output prefix | Path plus file name prefix. All output files are named `<prefix>.<suffix>`. The directory is created if it does not exist |
| 5 | Sample name | Written to the `sample` column of the ImmuneLENS and TcellExTRECT output |

Each analysis is switched on with its own flag. All of them take `TRUE` or 
`FALSE` and default to `FALSE`, so nothing runs unless requested.

| Flag | What it does | Output suffixes |
|---|---|---|
| `--run_find_trec_krec` | The TREC/KREC calling described above | `.circle_summary.tsv`, `.circle_reads.tsv`, `.discordant_reads.tsv`, `.split_reads.tsv` |
| `--make_circle_funnel` | Per-locus table showing how many reads remain after each step of the calling (reads in locus, circle-type reads before QC, after QC, classified). Requires `--run_find_trec_krec TRUE` | `.locus_funnel.tsv` |
| `--run_bam_read_counts` | Number of reads overlapping each region of the regions BED. Useful to normalize circle read counts for sequencing depth | `.region_read_counts.tsv` |
| `--run_bam_mapping_stats` | Summary statistics of insert size, mapping quality, mismatches and unaligned fraction over all properly paired reads. Useful as a per-sample QC and to judge the QC thresholds | `.properpair_mapping_stats.tsv` |
| `--run_find_dup_del` | Writes two BAM files for visual inspection (e.g. in IGV): all read pairs with a duplication/circle-type signature, and all read pairs with a deletion-type signature (correctly oriented mates far apart, or split reads that skip forward on the reference). The same QC thresholds apply, but the reads are not restricted to the RSS windows | `.find-dup-reads.bam`, `.find-del-reads.bam` (plus `.bai`) |
| `--run_immunelens` | Runs ImmuneLENS for TCRA, TCRB, TCRG and IGH to estimate T and B cell fractions from the coverage drop at the rearranged loci | `.ImmuneLENS.<receptor>.cell_fractions.tsv`, `.ImmuneLENS.<receptor>.segment_fractions.tsv`, `.ImmuneLENS.<receptor>.model_output.tsv` |
| `--run_extrect` | Runs TcellExTRECT to estimate the T cell fraction from TCRA coverage. Can be combined with `--run_immunelens` or run alone | `.ExTRECT.cell_fractions.tsv` |

The QC thresholds apply to `--run_find_trec_krec` and `--run_find_dup_del`:

| Flag | Default | Meaning |
|---|---|---|
| `--min_mapq` | 40 | Minimum mapping quality of every alignment of the pair |
| `--max_nm` | 15 | Maximum summed NM tag (edit distance) over all alignments of the pair |
| `--max_unaligned_frac` | 0.20 | Maximum fraction of unaligned (clipped) bases, averaged over both mates |
| `--min_distance` | 1000 | Minimum distance in bp between the two alignment start positions |

## Output files
All tables are tab-separated with a header line. Positions are 1-based 
leftmost alignment positions as in the BAM file.

### `<prefix>.circle_summary.tsv`
The main result: one row per sample with the number of circle-supporting read 
pairs per class. Each read pair is counted once.

| Column | Description |
|---|---|
| `sample` | File name of the input BAM (not the sample name argument) |
| `trec_a`, `trec_b`, `trec_d`, `trec_g` | Read pairs supporting an excision circle at TRA, TRB, TRD and TRG |
| `krec` | Read pairs supporting an excision circle at IGK |
| `igh_circle`, `igl_circle` | Read pairs supporting an excision circle at IGH and IGL |
| `other` | Circle-type read pairs that passed QC but do not connect two compatible RSS windows |
| `total` | All circle-type read pairs that passed QC (sum of the columns above) |

TRA and TRD share one locus and are separated by segment name: a pair is 
counted as TRA if it involves a TRAJ segment or deltaRec, and as TRD if it 
connects a TRDV (or TRAV/DV) segment with a TRDD segment or a TRDD segment 
with a TRDJ segment.

### `<prefix>.circle_reads.tsv`
One row per read pair that was counted in one of the TREC, KREC, IGH or IGL 
classes (pairs classified as `other` are not listed).

| Column | Description |
|---|---|
| `qname` | Read name |
| `evidence` | `split` or `discordant`. If a read pair shows both, it is reported as `split` |
| `classification` | `TRECa`, `TRECb`, `TRECd`, `TRECg`, `KREC`, `IGH_CIRCLE` or `IGL_CIRCLE` |
| `locus_group` | `TRA`, `TRB`, `TRD`, `TRG`, `IGK`, `IGH` or `IGL` |
| `rearrangement` | The two connected segments as `segment1:segment2`, ordered V, D, J (e.g. `TRAV12-1:TRAJ23`). If the two alignments overlap several compatible windows, one combination is reported, preferring V-J over V-D over D-J |

### `<prefix>.discordant_reads.tsv` and `<prefix>.split_reads.tsv`
All candidate circle-type read pairs in the BAM **before** the QC thresholds 
and the RSS window requirement are applied, one row per pair. They contain 
every value the QC filter uses, so that thresholds can be re-evaluated without 
re-running the pipeline.

In `discordant_reads.tsv`, columns ending in `.r1` and `.r2` describe the two 
mates. In `split_reads.tsv`, `.p` is the primary alignment of the split read, 
`.s` its supplementary alignment and `.mate` the primary alignment of its mate.

| Column | Description |
|---|---|
| `qname` | Read name |
| `rname`, `pos`, `strand`, `cigar`, `flag` | Chromosome, start position, strand, CIGAR string and SAM flag of the alignment |
| `mapq`, `nm` | Mapping quality and NM tag of the alignment |
| `sa` | SA tag (discordant table only) |
| `unaligned_frac.*` | Fraction of the read that is not aligned. For a split read (`.ps`), bases covered by either the primary or the supplementary alignment count as aligned |
| `unaligned_frac` | Mean of the unaligned fractions of both mates; this is the value the QC filter uses |
| `r1r2_distance` / `ps_distance` | Distance in bp between the two alignment start positions |
| `region.*` | Name of the region in the regions BED that contains the alignment start (empty if none, several names joined by `_`) |
| `mrnm`, `mpos`, `mate_strand` | Mate chromosome, position and strand as recorded on the split read (split table only) |
| `is_r1`, `is_r2`, `mate_is_r1` | Which mate of the pair is the split read (split table only) |
| `p_query_start`, `s_query_start`, `primary_is_first` | Number of clipped bases before each alignment in read orientation, and whether the primary alignment comes first on the read (split table only) |
| `first_pos`, `second_pos` | Reference start of the alignment that comes first / second on the read (split table only) |
| `circle_start`, `circle_end` | Reference interval spanned by the two alignments, i.e. the inferred circle (split table only) |
| `has_mate` | Whether the mate's primary alignment is present in the BAM (split table only) |

### `<prefix>.locus_funnel.tsv`
One row per locus (TRA, TRD, TRB, TRG, IGK, IGH, IGL).

| Column | Description |
|---|---|
| `locus` | Locus |
| `funnel_locus` | Locus used for the first three counts. TRA and TRD share the funnel locus `TRA_TRD`, so their first three counts are identical |
| `n_reads_in_locus` | Read names with a primary alignment overlapping the locus |
| `n_circle_pre_qc` | Circle-type read pairs with an alignment start in the locus, before QC |
| `n_circle_post_qc` | The same after the QC thresholds |
| `n_circle_classified` | Read pairs counted for this locus in `circle_summary.tsv` |

### `<prefix>.region_read_counts.tsv`
One row per region of the regions BED.

| Column | Description |
|---|---|
| `region` | Region name |
| `n_unique_reads` | Read names with any alignment (primary or supplementary) overlapping the region |
| `n_unique_primary` | Read names with a primary alignment overlapping the region |

### `<prefix>.properpair_mapping_stats.tsv`
A single row with summary statistics over all primary alignments of properly 
paired reads: mean, standard deviation, median and tail quantiles of the 
absolute insert size (`*_isize`, 95% and 99% quantile), mapping quality 
(`*_mapq`, 5% and 1% quantile), NM tag (`*_nm`, 95% and 99% quantile) and 
unaligned fraction (`*_unaligned_frac`, 95% and 99% quantile).

### `<prefix>.find-dup-reads.bam` and `<prefix>.find-del-reads.bam`
Indexed BAM files with all alignments of the read pairs that show a 
duplication/circle-type or a deletion-type signature and pass the QC 
thresholds.

### ImmuneLENS and TcellExTRECT output
For each receptor (TCRA, TCRB, TCRG, IGH), the three tables returned by 
`runImmuneLENS` are written unchanged:
- `<prefix>.ImmuneLENS.<receptor>.cell_fractions.tsv`: estimated cell fraction
- `<prefix>.ImmuneLENS.<receptor>.segment_fractions.tsv`: per-segment usage
- `<prefix>.ImmuneLENS.<receptor>.model_output.tsv`: fitted model values

`<prefix>.ExTRECT.cell_fractions.tsv` is the table returned by 
`runTcellExTRECT` (`sample`, `TCRA.tcell.fraction` with lower and upper bound, 
`qcFit`). See the ImmuneLENS and TcellExTRECT documentation for details on the 
columns.

### Empty results
Files are always written, so that a missing file means the run failed:
- If no circle-type read passes QC, `circle_summary.tsv` contains zeros and 
  `circle_reads.tsv` is empty.
- If there are no candidate reads, `discordant_reads.tsv` and 
  `split_reads.tsv` are empty files without a header.
- If a receptor has no coverage, the three ImmuneLENS files for this receptor 
  are empty files.
- If TcellExTRECT fails its internal QC, `ExTRECT.cell_fractions.tsv` is an 
  empty file (when run together with ImmuneLENS) or a single row of `NA` (when 
  run alone).

## Assumptions and limitations
- **Reference genome**: hg38. The coordinates in BCR_TCR_regions.bed and 
  VDJ_flanking_800bp_windows.tsv are hg38, and ImmuneLENS is run in hg38 mode. 
  Chromosome names may be with or without the `chr` prefix in the BAM.
- **Sequencing data**: paired-end short-read whole-genome sequencing. 
  Single-end reads are ignored, and long reads are not supported.
- **Aligner**: the BAM must come from an aligner that reports split reads as 
  supplementary alignments, writes the NM tag, and uses a MAPQ scale on which 
  the default threshold of 40 is meaningful (e.g. BWA-MEM or DRAGEN, where the 
  maximum is 60).
- **Duplicates** must be marked in the BAM; reads flagged as duplicates are 
  ignored.
- **Read names** must be unique per read pair.
- **Both mates must be in the BAM.** A discordant pair is only found if both 
  mates were extracted in step 1, which is the case when both map within the 
  same locus of BCR_TCR_regions.bed.
- **Same-chromosome events only.** Both alignments of a circle-supporting pair 
  must be on the same chromosome and connect segments of the same locus.
- **Windows on alternate contigs.** VDJ_flanking_800bp_windows.tsv also 
  contains windows on alt/fix contigs and orphon genes on other chromosomes. 
  These are only used if reads from these regions are in the BAM, which is not 
  the case with the BCR_TCR_regions.bed provided here.
- **Window file format.** VDJ_flanking_800bp_windows.tsv has no header and 
  seven columns: chromosome, start, end (1-based, inclusive), segment name, 
  segment type (V, D or J), locus group, and side of the segment on which the 
  window lies. Windows are 800 bp unless shortened to avoid overlapping the 
  window of a neighbouring segment.
- **Counts are raw read counts.** They are not normalized for sequencing depth 
  or for the fraction of T and B cells in the sample. Use e.g. the region read 
  counts and the ImmuneLENS cell fractions for normalization downstream.
- **Memory.** All alignments of the extracted BAM are loaded into memory (see 
  the memory requirements above).

