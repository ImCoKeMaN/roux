	.syntax unified
	.arch armv7-a
	.thumb
	.equ PARA, 0x20038
	.equ HOME, 0x21200
	.equ CHIP, 0x03006200
	.equ NOTE, 0x07000134
	.equ TRYING, 0x4d555420

	.text
	.thumb_func
choose:
	push	{r4, lr}
	bl	ident
	ldr	r1, =PARA
	ldr	r2, =NOTE
	ldr	r3, [r1, #92]
	ldr	r12, =TRYING
	ldr	r4, [r2]
	bic	r4, r4, #1
	cmp	r4, r12
	beq	unfinished
	cmp	r3, #0
	bge	select
	ldr	r4, [r1, #124]
	cmp	r4, r0
	bne	train
	str	r12, [r2]
	b	select
unfinished:
	add	r12, r12, #1
	str	r12, [r2]
train:
	bic	r3, r3, #0x80000000
	str	r3, [r1, #92]
select:
	pop.w	{r4, lr}
	b.w	SELECT

	.balign 4
	.thumb_func
start:
	push	{r3, r4, r5, lr}
	mov	r4, r1
	bl	INIT
	cbnz	r0, good
	ldr	r3, [r4, #92]
	cmp	r3, #0
	bge	leave
	ldr	r5, =NOTE
	ldr	r1, =TRYING
	ldr	r2, [r5]
	cmp	r2, r1
	bne	leave
	adds	r1, r1, #1
	str	r1, [r5]
	bic	r3, r3, #0x80000000
	str	r3, [r4, #92]
	bl	SELECT
	movs	r0, #0
	mov	r1, r4
	bl	INIT
	cbz	r0, leave
good:
	mov	r5, r0
	bl	ident
	str	r0, [r4, #124]
	mov	r0, r5
leave:
	pop	{r3, r4, r5, pc}

ident:
	ldr	r3, =CHIP
	ldr	r0, [r3]
	movs	r2, #3
1:	ldr	r1, [r3, #4]!
	eor	r0, r1, r0, ror #7
	subs	r2, r2, #1
	bne	1b
	orr	r0, r0, #1
	bx	lr
	.ltorg
finish:
	.org 0x233c0 - HOME
	.thumb_func
SELECT:
	nop
	.org 0x277ec - HOME
	.thumb_func
INIT:
	nop
	.global choose, start, finish
